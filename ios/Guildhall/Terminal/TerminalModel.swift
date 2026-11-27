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

	private let backend: any TerminalBackend
	private let sleep: @Sendable (Duration) async throws -> Void
	private var loop: Task<Void, Never>?
	private var etag: String?
	private var polling = false
	private var again = false
	private var failures = 0
	private var cleared: String?

	/// The browser's tick (`web/terminal.ts:165`).
	static let interval: Duration = .seconds(2)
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
		composer.terminal = self
	}

	var halted: Bool {
		if case .stopped = status { return true }
		return false
	}

	// MARK: Polling

	/// Start polling, reading at once. Called when the screen appears and when the
	/// app comes back to the foreground. Does nothing once a refusal stopped it.
	func start() {
		guard loop == nil, !halted else { return }
		let sleep = self.sleep
		loop = Task { [weak self] in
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
	func resume() {
		guard halted else { return }
		status = grid == nil ? .loading : .live
		failures = 0
		start()
	}

	/// One poll, and how long to wait before the next; nil ends the loop.
	private func tick() async -> Duration? {
		await refresh()
		if halted { return nil }
		guard failures > 0 else { return Self.interval }
		let seconds = min(30, 2 << min(failures - 1, 4))
		return .seconds(seconds)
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
		defer { polling = false }
		repeat {
			again = false
			await readOnce()
		} while again && !halted
	}

	private func readOnce() async {
		let backend = self.backend
		let id = sessionID
		let tag = etag
		do {
			let read = try await deadline(Self.readDeadline) { try await backend.screen(sessionID: id, ifNoneMatch: tag) }
			// The screen went away while this was in the air.
			if halted { return }
			failures = 0
			guard let body = read.body else {
				// 304: nothing changed, nothing to decode or draw.
				if grid != nil { status = .live }
				return
			}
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
			fail(error)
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
	func press(_ key: TerminalKey) async {
		guard !halted else { return }
		// ⏎ and ⌃⏎ with text in the box mean "send this" (`web/termform.ts:207-254`).
		if key == .enter, hasText { return await send() }
		if key == .ctrlEnter, hasText { return await send(thenInterrupt: true) }
		keyPresses += 1
		let backend = self.backend
		let id = sessionID
		do {
			try await deadline(Self.readDeadline) { try await backend.key(sessionID: id, key: key) }
		} catch {
			let e = error as? TerminalError ?? .transient("Could not reach guildhall.")
			if e.stopsPolling { fail(e) } else { note = e.message }
			return
		}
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
		let backend = self.backend
		let id = sessionID
		do {
			let said = try await deadline(Self.sendDeadline) { try await backend.send(sessionID: id, text: text, idempotencyKey: key) }
			sending = false
			messageKey = nil
			keyText = nil
			note = said
			sendsConfirmed += 1
			if thenInterrupt {
				keyPresses += 1
				try? await deadline(Self.readDeadline) { try await backend.key(sessionID: id, key: .ctrlEnter) }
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

/// Run `op`, or throw a transient "did not answer in time" after `seconds`.
///
/// Here rather than trusting the backend's own timeout: the 35 s for a send is a
/// rule of this screen (API.md §5), and a request with no deadline never settles on a
/// phone changing networks — which left the browser's Send button disabled forever.
func deadline<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
	try await withThrowingTaskGroup(of: T.self) { group in
		group.addTask { try await op() }
		group.addTask {
			try await Task.sleep(for: .seconds(seconds))
			throw TerminalError.transient("The Mac did not answer in time.")
		}
		defer { group.cancelAll() }
		guard let first = try await group.next() else { throw CancellationError() }
		return first
	}
}
