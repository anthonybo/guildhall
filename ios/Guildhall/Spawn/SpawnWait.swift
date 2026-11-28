import Foundation

/// A session that was just started, waiting for its row to appear on the feed.
///
/// `POST /api/spawn` answers when cmux has made the tab, but `claude` takes 25-30 s to
/// register, so the row arrives on a later feed message (API.md "Waiting for the new
/// session", `web/app.ts:159-187,315-343`). Pure: the feed and the clock are passed in,
/// so the matching and the give-up can be tested without either.
struct SpawnWait: Hashable, Sendable {
	let started: SpawnAPI.Started
	/// When the wait began, moved later by every stretch spent in the background, so
	/// the 75 s are 75 s of somebody looking. Wall-clock, a trip to another app ran
	/// the limit out unseen.
	private(set) var since: Date
	/// Set while the app is in the background.
	private(set) var pausedAt: Date?
	/// When the app last came back from the background; nil if it never left.
	private(set) var resumedAt: Date?

	init(started: SpawnAPI.Started, since: Date) {
		self.started = started
		self.since = since
	}

	/// Comfortably past a slow 30 s start, so a session that is merely slow is not
	/// reported as failed. One stuck on the folder-trust prompt does not need longer: it
	/// shows as a "waiting to start" row (API.md §1) and is found like any other.
	static let limit: TimeInterval = 75

	enum Outcome: Hashable, Sendable {
		case waiting
		case found(Session)
		/// Nothing came up in time and nothing is waiting on a prompt. Look at the tab.
		case gaveUp
	}

	/// Found wins over late: a row that arrives on the same message as the deadline is
	/// still the one asked for, and opening it beats telling someone to go and look.
	///
	/// `receivedAt` is when `sessions` arrived. Back from the background, the list on
	/// screen is the one from before the app left, which cannot show a session that came
	/// up meanwhile — judging it said "Not up yet" about a session that was up. So after
	/// a trip away, it gives up only on a list received since coming back.
	func check(_ sessions: [Session], now: Date, receivedAt: Date? = nil) -> Outcome {
		if let match = Self.match(started, in: sessions) { return .found(match) }
		guard pausedAt == nil, now.timeIntervalSince(since) > Self.limit else { return .waiting }
		if let resumedAt, (receivedAt ?? .distantPast) < resumedAt { return .waiting }
		return .gaveUp
	}

	/// The app went to the background: stop the clock.
	mutating func pause(at now: Date) {
		if pausedAt == nil { pausedAt = now }
	}

	/// The app came back: start the clock again where it stopped.
	mutating func resume(at now: Date) {
		guard let pausedAt else { return }
		since = since.addingTimeInterval(max(0, now.timeIntervalSince(pausedAt)))
		self.pausedAt = nil
		resumedAt = now
	}

	/// The row for `started`, or nil while it has not appeared.
	///
	/// By the exact tab the server named, never by directory when there is a tab to go
	/// on: seven sessions here share `~/projects`, and matching on the directory once
	/// opened an unrelated session's terminal mid-conversation (MISTAKES.md, "Starting a
	/// session from the browser", #4). The directory is only for a server too old to
	/// answer with a workspace, and even then only a row that has a terminal to open.
	static func match(_ started: SpawnAPI.Started, in sessions: [Session]) -> Session? {
		let candidates = sessions.filter { s in
			guard let workspace = started.workspace else { return s.cwd == started.dir && s.hasTerminal }
			// The pane too, when the server reused a tab: its other pane may be live.
			return same(s.workspace, workspace) && (started.surface.map { same(s.surface, $0) } ?? true)
		}
		// The freshest when several match, as the browser does: the new one has only just
		// registered, and a directory (or a tab) may already have had a session in it.
		return candidates.min { ($0.stale ?? .infinity) < ($1.stale ?? .infinity) }
	}

	/// Two cmux ids naming the same thing, whatever their case: the reply names a new tab
	/// from `cmux workspace list` and a row's from cmux's state file, which disagree.
	private static func same(_ a: String?, _ b: String) -> Bool {
		guard let a else { return false }
		return a.caseInsensitiveCompare(b) == .orderedSame
	}
}
