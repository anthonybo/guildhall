import Foundation
import Observation

/// One open terminal: the polling, the keys, and the send. No views, so every rule
/// here is testable against `FakeTerminalBackend` (GuildhallTests/Terminal*).
///
/// The rules are the browser's (`web/termpoll.ts`, `web/termform.ts`), each of which
/// was a bug first:
///
/// - Poll every 2 s, never two reads at once; a read asked for mid-read runs once
///   when it lands, instead of being dropped.
/// - A poll gives way to a send, and runs once after it.
/// - Any 401/403/429 ends every request until the person acts (`TerminalError`).
/// - One idempotency key per composed message, reused on every retry of it.
@MainActor @Observable
final class TerminalModel {
	enum Status: Equatable {
		/// No screen yet.
		case loading
		case live
		/// The last read failed; still polling. The last screen stays up.
		case trouble(TerminalError)
		/// A refusal stopped polling. Only `resume()` starts it again.
		case stopped(TerminalError)
	}

	let sessionID: String
	private(set) var grid: TerminalGrid?
	private(set) var status: Status = .loading
	/// What is typed in the composer.
	var draft = ""
	/// Whether the message box has the keyboard. Here rather than private to the box so the
	/// key bar can offer to hide the keyboard and a tap on the screen can put it away:
	/// nothing could, and the keyboard covered half the screen being answered.
	var composing = false
	private(set) var sending = false
	/// One line above the composer: a send's note ("queued — …"), or why it failed.
	private(set) var note: String?
	/// The last send failed and can be retried with the same key.
	private(set) var sendFailed = false
	/// Increments on every key press and send result, for haptics.
	private(set) var keyPresses = 0
	private(set) var sendsConfirmed = 0

	/// The key for the message in the box, and the text it was made for. The text is
	/// kept so an EDITED message gets a new key: the browser reuses the key until a
	/// send is confirmed even if the text changed, and the server would then answer
	/// the edited message with the original's result for up to 2 minutes.
	private(set) var messageKey: String?
	private var keyText: String?
	/// Pictures and the slash menu, which edit `draft` (Composer/ComposerModel.swift).
	let composer: ComposerModel
	/// The pictures the screen draws, by the file name above each, fetched once and kept
	/// with the history's memory bound: the screen is rebuilt every poll, the picture not.
	let pictures: HistoryImages

	private let backend: any TerminalBackend
	private let sleep: @Sendable (Duration) async throws -> Void
	private var loop: Task<Void, Never>?
	private var etag: String?
	private var polling = false
	private var again = false
	private var failures = 0
	/// 304s in a row; see `quietInterval`.
	private var unchanged = 0
	private var cleared: String?
	/// The newest key's POST; the next waits for it (see `press`).
	private var lastKey: Task<Bool, Never>?

	/// The browser's tick (`web/terminal.ts:165`).
	static let interval: Duration = .seconds(2)
	/// The tick once the screen has sat still for `quietReads` reads in a row (10 s).
	/// Measured in the simulator, 120 of 139 reads of a screen at rest came back 304: a
	/// radio woken every 2 s to hear "unchanged". Any change, key or send goes straight
	/// back to 2 s, so a screen being worked on reads as fast as before.
	static let quietInterval: Duration = .seconds(5)
	static let quietReads = 5
	/// Longest wait between reads while the server is unreachable. The browser keeps
	/// polling every 2 s whatever happens; on a phone that is a radio kept awake
	/// for nothing, so failures back off 2, 4, 8, 16, 30 s, and the first success
	/// goes back to 2 s. 30 s is the browser's own ceiling for reconnecting the
	/// event stream (API.md §2).
	static let maxBackoff: Duration = .seconds(30)
	/// Deadlines: 20 s for a read or a key (`web/termstate.ts:227-243`), 35 s for a
	/// send, because a long message to a Codex pane measured 21.4 s to submit
	/// (API.md §5).
	static let readDeadline: Double = 20
	static let sendDeadline: Double = 35
	/// The server's limit on one message (`src/ask.ts:28,58`).
	static let maxCharacters = 20_000

	init(sessionID: String, backend: any TerminalBackend, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
		self.sessionID = sessionID
		self.backend = backend
		self.sleep = sleep
		composer = ComposerModel(sessionID: sessionID, backend: backend)
		pictures = HistoryImages { try await backend.picture(sessionID: sessionID, name: $0) }
		composer.terminal = self
	}

	/// The screen is gone for good — popped, or replaced by a deep link. A history pushed
	/// over it does not get here: the screen's state lives on beneath it. A picture still
	/// uploading carried on for up to 150 s into a draft nobody could send any more.
	deinit {
		let composer = self.composer
		Task { @MainActor in composer.cancelAll() }
	}

	var halted: Bool {
		if case .stopped = status { return true }
		return false
	}

	// MARK: Polling

	/// Start polling, reading at once. Called when the screen appears and when the
	/// app comes back to the foreground. Does nothing once a refusal stopped it.
	func start() { start(clearingRefusal: false) }

	private func start(clearingRefusal: Bool) {
		guard loop == nil, !halted else { return }
		let sleep = self.sleep
		let backend = self.backend
		loop = Task { [weak self] in
			// Only `resume()` passes true: the person asked, so one request goes out.
			if clearingRefusal { await backend.clearRefusal() }
			while !Task.isCancelled {
				guard let delay = await self?.tick() else { return }
				try? await sleep(delay)
			}
		}
	}

	/// Stop polling: the screen went away, or the app went to the background. A
	/// terminal is only worth reading while somebody is looking at it.
	func stop() {
		loop?.cancel()
		loop = nil
	}

	/// After a refusal, once the person has done something about it. Never automatic.
	/// Clears the shared refusal latch first, so the tap costs exactly one request —
	/// before, the latch answered for the server and "Try again" never reached it.
	func resume() {
		guard halted else { return }
		status = grid == nil ? .loading : .live
		failures = 0
		start(clearingRefusal: true)
	}

	/// One poll, and how long to wait before the next; nil ends the loop.
	private func tick() async -> Duration? {
		await refresh()
		if halted { return nil }
		guard failures > 0 else { return unchanged >= Self.quietReads ? Self.quietInterval : Self.interval }
		return failureBackoff(failures)
	}

	/// Read the screen now, unless a send is in flight. A read already in flight is
	/// not overlapped: it is followed by exactly one more (`web/termpoll.ts:48-64`).
	func refresh() async {
		guard !halted, !sending else { return }
		if polling {
			again = true
			return
		}
		polling = true
		repeat {
			again = false
			await readOnce()
		} while again && !halted && !Task.isCancelled
		polling = false
		// A read asked for while a stopped loop's read was still landing (stop(), then
		// start() again) belongs to the new loop. Run here it would be canceled with the
		// old one, and the new loop would show nothing for a whole interval. Only if
		// there is a new loop: after a plain stop() nobody is looking, and the read
		// went out anyway.
		if again {
			again = false
			if !halted, loop != nil { Task { await self.refresh() } }
		}
	}

	private func readOnce() async {
		let backend = self.backend
		let id = sessionID
		let tag = etag
		let asked = pane
		do {
			let read = try await deadline(Self.readDeadline) { try await backend.screen(sessionID: id, pane: asked, ifNoneMatch: tag) }
			// The screen went away, or another pane was picked, while this was in the air.
			if halted || pane != asked { return }
			failures = 0
			guard let body = read.body else {
				// 304: nothing changed, nothing to decode or draw.
				if grid != nil { status = .live }
				unchanged += 1
				return
			}
			unchanged = 0
			etag = read.etag
			let next: TerminalGrid?
			do {
				next = try TerminalGrid.decode(body)
			} catch {
				throw TerminalError.transient("The screen came back unreadable.")
			}
			// Repaint only when something drawn changed (see TerminalGrid).
			if let next, next != grid { grid = next }
			status = .live
		} catch {
			// Stopped while this was in the air: the failure is the cancellation, not the
			// server, and reporting it flashed "trouble" over a healthy screen on every
			// quick stop()/start() (leaving and coming back, a background trip).
			if Task.isCancelled { return }
			fail(error)
		}
	}

	// MARK: Other panes

	/// Which pane of the tab is on screen: nil for the session's own, or the surface of
	/// another (a backlog beside the chat). Viewing only: keys and sends still go to the
	/// session. A change drops the old screen at once, so the chat is never shown under
	/// the backlog's name, and reads the new one.
	var pane: String? {
		didSet {
			guard pane != oldValue else { return }
			(etag, grid, unchanged) = (nil, nil, 0)
			if !halted { status = .loading; Task { await refresh() } }
		}
	}

	/// A tap at a cell of the pane on screen, then a look once it has redrawn (the
	/// browser's 250 ms). Never the session's own pane, which the server refuses anyway.
	func click(row: Int, col: Int) async {
		guard let pane, !halted else { return }
		let backend = self.backend
		let id = sessionID
		do {
			try await deadline(Self.readDeadline) { try await backend.click(sessionID: id, pane: pane, row: row, col: col) }
			try? await sleep(.milliseconds(250))
			await refresh()
		} catch {
			let e = error as? TerminalError ?? .transient("Could not reach guildhall.")
			if e.stopsPolling { fail(e) } else { note = e.message }
		}
	}

	private func fail(_ error: Error) {
		let e = error as? TerminalError ?? .transient("Could not reach guildhall.")
		// Forget the tag with a failure, or the next read is answered "unchanged"
		// against a screen that is showing an error (`web/termpoll.ts:83-91`).
		etag = nil
		if e.stopsPolling {
			status = .stopped(e)
			stop()
		} else {
			failures += 1
			status = .trouble(e)
		}
	}

	// MARK: Keys

	/// Press a key, then look: wait 120 ms for the program to redraw, wait for a read
	/// already in flight (bounded at 1.2 s), and read (`web/termpoll.ts:16-45`).
	/// Without the wait the read races the terminal and fetches the frame from before
	/// the key.
	///
	/// Not async: the press is queued before this returns, so keys reach the server in
	/// the order they were tapped. Each tap used to be its own task and POST, and Down,
	/// Down, Return could land as Down, Return, Down — answering a prompt with the
	/// wrong option. Only the POSTs are queued; the looks after them coalesce in
	/// `refresh()`. The returned task is the whole press, for tests.
	@discardableResult
	func press(_ key: TerminalKey) -> Task<Void, Never> {
		guard !halted else { return Task {} }
		// ⏎ and ⌃⏎ with text in the box mean "send this" (`web/termform.ts:207-254`).
		if key == .enter, hasText { return Task { await self.send() } }
		if key == .ctrlEnter, hasText { return Task { await self.send(thenInterrupt: true) } }
		keyPresses += 1
		let post = enqueue(key)
		return Task {
			guard await post.value else { return }
			await self.look()
		}
	}

	/// Puts `key`'s POST at the back of the queue; the task says whether it got there.
	private func enqueue(_ key: TerminalKey) -> Task<Bool, Never> {
		let before = lastKey
		let post = Task { () -> Bool in
			_ = await before?.value
			return await self.post(key)
		}
		lastKey = post
		return post
	}

	/// One key to the server; false if it did not get there.
	private func post(_ key: TerminalKey) async -> Bool {
		// A refusal on a key ahead in the queue ends the ones behind it: each would send
		// the refused password again.
		guard !halted else { return false }
		let backend = self.backend
		let id = sessionID
		do {
			try await deadline(Self.readDeadline) { try await backend.key(sessionID: id, key: key) }
			return true
		} catch {
			let e = error as? TerminalError ?? .transient("Could not reach guildhall.")
			if e.stopsPolling { fail(e) } else { note = e.message }
			return false
		}
	}

	private func look() async {
		// Someone is typing: back to the quick tick even if this read is a 304.
		unchanged = 0
		try? await sleep(.milliseconds(120))
		var waited = 0
		while polling, waited < 12 {
			try? await sleep(.milliseconds(100))
			waited += 1
		}
		await refresh()
	}

	// MARK: Sending

	var hasText: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
	var tooLong: Bool { draft.count > Self.maxCharacters }

	/// Send what is typed. On failure the text goes back in the box (if the box is
	/// still empty) and the same key is used when it is sent again, so a send that
	/// arrived but whose reply was lost cannot arrive twice (`src/once.ts`).
	func send(thenInterrupt: Bool = false) async {
		// The server refuses a line break (`src/ask.ts:24`); the composer already turns
		// them into spaces, this is the guarantee.
		let text = TerminalModel.oneLine(draft)
		guard !text.trimmingCharacters(in: .whitespaces).isEmpty, !sending, !halted else { return }
		// Return and ⏎ send too, not only the button: a picture still on its way has no
		// path in the text yet, and the message would go without it.
		guard !composer.busy else {
			note = "Wait for the picture to attach, then send."
			return
		}
		guard text.count <= Self.maxCharacters else {
			note = "That is \(text.count) characters; one message can be at most 20,000."
			return
		}
		if messageKey == nil || keyText != text {
			messageKey = TerminalModel.newKey()
			keyText = text
		}
		let key = messageKey!
		draft = ""
		cleared = nil
		note = nil
		sendFailed = false
		sending = true
		// Keys tapped before Send land first: an Esc or a Down still queued is meant for
		// the screen as it was, and the message overtaking it answered a prompt with
		// the text, or had the Esc land on the message.
		_ = await lastKey?.value
		if halted {
			// A key ahead of it was refused; sending would spend the password again.
			sending = false
			if draft.isEmpty { draft = text }
			return
		}
		let backend = self.backend
		let id = sessionID
		do {
			let said = try await deadline(Self.sendDeadline) { try await backend.send(sessionID: id, text: text, idempotencyKey: key) }
			sending = false
			// The box was cleared above, but a sent message was seen still sitting in it
			// afterwards with no failure note (2026-12-15). A multi-line TextField cleared
			// while the keyboard holds a pending suggestion can be handed its old text
			// back. Delivered means it does not belong there: drop it only if it is
			// exactly what went, so anything typed since is kept.
			if draft == text { draft = "" }
			messageKey = nil
			keyText = nil
			note = said
			sendsConfirmed += 1
			if thenInterrupt {
				// Through the queue, so it cannot overtake a key tapped while the send
				// was in the air.
				keyPresses += 1
				_ = await enqueue(.ctrlEnter).value
			}
		} catch {
			sending = false
			let e = error as? TerminalError ?? .transient("Could not reach guildhall.")
			if draft.isEmpty { draft = text }
			if e.stopsPolling {
				fail(e)
				return
			}
			sendFailed = true
			// A timeout or a dropped connection is not evidence the message failed, and
			// saying "failed" is what invited the duplicate (API.md §5).
			if case .transient(let m) = e {
				note = "\(m) It may still have gone through; sending again is safe, it will not arrive twice."
			} else {
				note = e.message
			}
		}
		await refresh()
	}

	/// Clear the box, keeping the text for one undo: a long message is tedious to
	/// lose to a mis-tap (`web/termform.ts:85-125`).
	func clearDraft() {
		if let back = cleared {
			draft = back
			cleared = nil
		} else if !draft.isEmpty {
			cleared = draft
			draft = ""
		}
	}

	var canUndoClear: Bool { cleared != nil && draft.isEmpty }

	/// Called as the person types: typing ends the undo.
	func edited() {
		if !draft.isEmpty { cleared = nil }
	}

	func dismissNote() {
		note = nil
		sendFailed = false
	}

	// MARK: The session's character

	/// A look the server gave this session from this screen, and the look it replaced.
	struct Reroll: Equatable, Sendable {
		var palette: Int
		var hueShift: Int
		var replacedPalette: Int
		var replacedHueShift: Double
	}

	/// The last new character asked for here, worn by the title until the feed has it.
	private(set) var reroll: Reroll?
	/// True while one is being asked for: a second press would only change it twice.
	private(set) var changingLook = false
	/// Increments on every new character, for the haptic.
	private(set) var looksChanged = 0

	/// Ask the server for a different character (`POST /api/look`). One request per
	/// press, never retried. A refused password stops the screen like a refused key does,
	/// since the latch below would refuse its next read anyway; anything else is a note.
	func changeLook(from current: CharacterLook?) async {
		guard !changingLook, !halted else { return }
		changingLook = true
		defer { changingLook = false }
		let backend = self.backend
		let id = sessionID
		do {
			let new = try await deadline(Self.readDeadline) { try await backend.newLook(sessionID: id) }
			if let current {
				reroll = Reroll(palette: new.palette, hueShift: new.hueShift, replacedPalette: current.palette, replacedHueShift: current.hueShift)
			}
			looksChanged += 1
		} catch {
			let e = error as? TerminalError ?? .transient("Could not reach guildhall.")
			if e.stopsPolling { fail(e) } else { note = e.message }
		}
	}

	/// What the title should draw, given what the feed says the session looks like.
	///
	/// The new character while the feed still shows the one it replaced — up to one push,
	/// about 2 s — and the feed's own look the moment it says anything else. Compared
	/// rather than kept until the next push, so a character changed again from the
	/// browser later is not hidden behind this one.
	func titleLook(_ feed: CharacterLook?) -> CharacterLook? {
		guard var look = feed, let r = reroll, look.palette == r.replacedPalette, look.hueShift == r.replacedHueShift else { return feed }
		look.palette = r.palette
		look.hueShift = Double(r.hueShift)
		return look
	}

	/// Line breaks become spaces: the server takes one line per message.
	nonisolated static func oneLine(_ text: String) -> String {
		text.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
	}

	/// 16 random bytes, hex — the browser's key (`web/termstate.ts:211-223`), within
	/// the server's 8–128 characters.
	nonisolated static func newKey() -> String {
		var rng = SystemRandomNumberGenerator()
		return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &rng)) }.joined()
	}
}
