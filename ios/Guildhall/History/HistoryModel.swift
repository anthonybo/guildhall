import Foundation
import Observation

/// One open history: the pages read so far, reading further back, and staying current.
/// No views, so every rule here is testable against a stub server.
///
/// The rules are the browser's (`web/transcript.ts`), each of which was a bug first:
///
/// - Newest page first; older pages on reaching the top, by `before=<cursor>`, until
///   the cursor comes back null.
/// - Every 3 s while visible, `after=<end>` for what was written since. Read once on
///   opening, a reply that arrived while it was open was never shown.
/// - `{reset:true}` means too much changed: drop everything and read the newest page.
/// - The newest page is rebuilt whole on an update, not appended to, because a tool's
///   result often arrives after its call was drawn and only a rebuild puts it under it.
/// - Never two reads at once.
/// - Any refusal of the control password stops it until the person acts (API.md §0.3).
@MainActor @Observable
final class HistoryModel {
	enum Status: Equatable {
		case loading
		case live
		/// The last read failed; still polling. What was read stays up.
		case trouble(String)
		/// A refusal, or the session is gone. Polling has stopped.
		case stopped(String)
	}

	/// One page as fetched. `key` names it in row ids, so a rebuild keeps them.
	struct Page: Equatable {
		let key: String
		var entries: [TranscriptEntry]
	}

	let sessionID: SessionID
	/// Oldest first.
	private(set) var pages: [Page] = []
	private(set) var rows: [HistoryRow] = []
	private(set) var status: Status = .loading
	/// Where the page before the oldest one read starts; nil before the first read.
	private(set) var cursor: Int?
	/// The start of the conversation has been read.
	private(set) var exhausted = false
	/// Where the newest complete line ended, to ask for what came after.
	private(set) var end: Int?
	private(set) var loadingOlder = false
	/// Bumps each time the newest page is rebuilt from an update, so the view can follow
	/// along when the reader is at the bottom.
	private(set) var appended = 0

	let api: TranscriptAPI
	private let sleep: @Sendable (Duration) async throws -> Void
	private var loop: Task<Void, Never>?
	private var busy = false
	/// `loadOlder` calls waiting for the read in flight to finish.
	@ObservationIgnored private var idle: [CheckedContinuation<Void, Never>] = []
	/// Failed reads in a row, for the backoff.
	private var failures = 0
	/// Bumps on a reset, so a read that started before it is thrown away when it lands.
	private var generation = 0

	/// The browser's tick (`web/transcript.ts:433`): a reply shows up about as fast as
	/// it is written, and an idle session costs one small read that comes back empty.
	static let interval: Duration = .seconds(3)

	init(sessionID: SessionID, api: TranscriptAPI, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
		self.sessionID = sessionID
		self.api = api
		self.sleep = sleep
	}

	var halted: Bool {
		if case .stopped = status { return true }
		return false
	}

	// MARK: Polling

	/// Start reading: the newest page if none is loaded, then every 3 s what is new.
	/// Called when the view appears and when the app comes back to the foreground.
	func start() { start(clearingRefusal: false) }

	private func start(clearingRefusal: Bool) {
		guard loop == nil, !halted else { return }
		let sleep = self.sleep
		let api = self.api
		loop = Task { [weak self] in
			// Only `resume()` passes true: the person asked, so one request goes out.
			if clearingRefusal { await api.api.retry() }
			while !Task.isCancelled {
				guard let delay = await self?.tick() else { return }
				try? await sleep(delay)
			}
		}
	}

	/// One poll, and how long to wait before the next; nil ends the loop. Until a page
	/// has arrived the poll IS the first read, so a history opened with no signal fills
	/// in once there is one.
	///
	/// Failures back off as the terminal's do (`failureBackoff`): a Mac out of reach was
	/// asked every 3 s for as long as the history stayed open.
	private func tick() async -> Duration? {
		guard !halted else { return nil }
		if pages.isEmpty { await loadNewest() } else { await catchUp() }
		if halted { return nil }
		return failures > 0 ? failureBackoff(failures) : Self.interval
	}

	/// Stop polling: the view went away or the app went to the background.
	func stop() {
		loop?.cancel()
		loop = nil
	}

	/// After a refusal, once the person has done something about it. Never automatic.
	/// Clears the shared refusal latch first, so the tap costs exactly one request —
	/// before, the latch answered for the server and "Try again" never reached it.
	func resume() {
		guard halted else { return }
		status = pages.isEmpty ? .loading : .live
		failures = 0
		start(clearingRefusal: true)
	}

	// MARK: Reading

	/// Read the newest page, replacing anything read before.
	func loadNewest() async {
		guard !busy, !halted else { return }
		busy = true
		defer { finished() }
		let started = generation
		do {
			let page = try await api.page(sessionID: sessionID)
			guard started == generation else { return }
			generation += 1
			pages = [Page(key: "n\(generation)", entries: page.entries)]
			cursor = page.cursor
			exhausted = page.cursor == nil
			end = page.end
			status = .live
			failures = 0
			rebuild()
		} catch {
			fail(error)
		}
	}

	/// Read the page before the oldest one. Called on reaching the top.
	///
	/// Waits out a read already in flight rather than returning: the view asks only when
	/// its top spinner appears, so a call dropped because a catch-up was in the air left
	/// the spinner on screen with nothing coming until it was scrolled away and back.
	func loadOlder() async {
		while busy { await withCheckedContinuation { idle.append($0) } }
		// The spinner that asked scrolled away while this waited: its task is canceled,
		// and the page would be fetched for nobody.
		if Task.isCancelled { return }
		guard !busy, !halted, !exhausted, let before = cursor, !pages.isEmpty else { return }
		busy = true
		loadingOlder = true
		defer {
			finished()
			loadingOlder = false
		}
		let started = generation
		do {
			let page = try await api.page(sessionID: sessionID, before: before)
			guard started == generation else { return }
			// Keyed by the cursor it was fetched with: that never changes for this page.
			pages.insert(Page(key: "b\(before)", entries: page.entries), at: 0)
			cursor = page.cursor
			exhausted = page.cursor == nil
			status = .live
			failures = 0
			rebuild()
		} catch {
			fail(error)
		}
	}

	/// What the session wrote since `end`, folded into the newest page.
	func catchUp() async {
		guard !busy, !halted, let end, !pages.isEmpty else { return }
		busy = true
		let started = generation
		let update: TranscriptUpdate
		do {
			update = try await api.since(sessionID: sessionID, end: end)
		} catch {
			finished()
			fail(error)
			return
		}
		finished()
		failures = 0
		guard started == generation else { return }
		switch update {
		case .reset:
			// Too much since the last look: start over from the newest page.
			pages = []
			rows = []
			cursor = nil
			exhausted = false
			self.end = nil
			await loadNewest()
		case .entries(let entries, let newEnd):
			self.end = newEnd
			status = .live
			guard !entries.isEmpty else { return }
			pages[pages.count - 1].entries.append(contentsOf: entries)
			rebuild()
			appended += 1
		}
	}

	private func rebuild() {
		rows = TranscriptLayout.marked(pages.flatMap { TranscriptLayout.rows($0.entries, page: $0.key) })
	}

	/// A read is over: let the next one in, and wake any `loadOlder` waiting for it.
	private func finished() {
		busy = false
		let waiting = idle
		idle = []
		for w in waiting { w.resume() }
	}

	private func fail(_ error: Error) {
		// Stopped while this was in the air: the failure is the cancellation, not the
		// server, and showing it flashed "trouble" on every quick stop()/start().
		if Task.isCancelled { return }
		let message: String
		if let e = error as? APIError {
			message = e.message
			if case .server(404, let words) = e {
				// The session ended, or its transcript is gone: nothing more will come.
				stopWith(words ?? "That session is gone.")
				return
			}
			if e.needsPerson {
				stopWith(message)
				return
			}
		} else {
			message = error.localizedDescription
		}
		failures += 1
		status = .trouble(message)
	}

	/// Ends polling until `resume()`. A refused password must never be sent again on a
	/// timer: the server locks a device out after five wrong tries.
	private func stopWith(_ message: String) {
		status = .stopped(message)
		loop?.cancel()
		loop = nil
	}
}
