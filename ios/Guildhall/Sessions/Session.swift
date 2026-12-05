import Foundation

/// Whose move it is (API.md §1 `state`, `src/data/types.ts:3-13`).
///
/// A string the server may extend, so an unknown value is kept rather than refused:
/// a newer server adding a state must not empty the list.
enum SessionState: Hashable, Sendable {
	/// The transcript shows an API error or a failed stop. Yours.
	case error
	/// Blocked on you: a question, a permission, or a prompt before it can start.
	case needs
	/// Claude is working on it.
	case working
	/// Running a shell command.
	case shell
	/// Finished, and the tab is unread. Yours to look at.
	case review
	/// Finished in the last 30 minutes.
	case done
	/// Idle for longer than that.
	case parked
	case unknown(String)

	init(_ raw: String) {
		switch raw {
		case "error": self = .error
		case "needs": self = .needs
		case "working": self = .working
		case "shell": self = .shell
		case "review": self = .review
		case "done": self = .done
		case "parked": self = .parked
		default: self = .unknown(raw)
		}
	}

	/// The server's own urgency order (`RANK` in `src/data/types.ts:13`); unknown last.
	var rank: Int {
		switch self {
		case .error: 0
		case .needs: 1
		case .working: 2
		case .shell: 3
		case .review: 4
		case .done: 5
		case .parked: 6
		case .unknown: 7
		}
	}
}

/// One session as `/api/sessions` and every stream message describe it.
///
/// Every field but `id` is optional, and a field of the wrong type reads as absent
/// rather than failing: this decodes a server that is updated on its own schedule,
/// and one new or changed field must never blank the whole list.
struct Session: Identifiable, Hashable, Sendable, Decodable {
	struct Pane: Hashable, Sendable, Decodable {
		let surface: String
		let title: String?
		/// Where the pane's shell is; absent from servers before 0.16.2.
		var dir: String? = nil
	}

	let id: String
	var pid: Int?
	var name: String?
	var proj: String?
	var away: String?
	var distinct: String?
	var cwd: String?
	var stateRaw: String?
	var waitingFor: String?
	/// Milliseconds since the registry last wrote about it, as of the snapshot's `at`.
	var stale: Double?
	var title: String?
	var doing: String?
	var short: String?
	var last: String?
	var ctxUsed: Double?
	var ctxLimit: Double?
	var tab: Int?
	/// Absent means no terminal: screen, key, click and fit answer 404 (API.md §1).
	var workspace: String?
	var surface: String?
	var panes: [Pane]?
	var deferred: String?
	var unread: Bool?
	var toolKind: String?
	var turns: Int?
	var agents: String?
	var agent: String?
	/// Which worker sprite sheet, and how far its hue is turned: the session's identity
	/// in the office, assigned by the server so the phone draws the same person.
	var palette: Int?
	var hueShift: Double?
	/// Rank from work done (`levelFor` in src/data/score.ts), and the score behind it.
	var level: Int?
	var xp: Double?

	var state: SessionState { SessionState(stateRaw ?? "") }

	/// What the list shows as the name: the project, with the discriminator the server
	/// adds only when two live sessions share a name.
	var displayName: String {
		// The project first, as the browser's list and the office's nameplates show it.
		// `name` is the server's internal label — folder plus a code — so a session started
		// in ~/projects itself read "projects-5b" here while the browser said "example-project".
		let base = [proj, name].compactMap { $0 }.first { !$0.isEmpty } ?? "Session"
		// Then what the browser shows beside it (`web/list.ts`): where it moved to, else
		// which of two same-named sessions this is.
		if let away, !away.isEmpty { return "\(base) → \(away)" }
		guard let distinct, !distinct.isEmpty else { return base }
		return "\(base) · \(distinct)"
	}

	/// One short line of what it is doing: the few words the server made for exactly
	/// this (which already folds in `waitingFor`, `src/data.ts:156`), else the longer
	/// line. `short` may be "" (API.md §1), so empty falls through too.
	var activity: String? {
		[short, doing, last].compactMap { $0 }.first { !$0.isEmpty }
	}

	/// Whether a terminal can be opened for it at all.
	var hasTerminal: Bool { workspace.map { !$0.isEmpty } ?? false }

	init(id: String) { self.id = id }

	private enum Keys: String, CodingKey {
		case id, pid, name, proj, away, distinct, cwd, state, waitingFor, stale, title, doing, short, last
		case ctxUsed, ctxLimit, tab, workspace, surface, panes, deferred, unread, toolKind, turns, agents, agent
		case palette, hueShift, level, xp
	}

	init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: Keys.self)
		id = try c.decode(String.self, forKey: .id)
		// `try?` per field: a wrong type on one field must cost that field only.
		func get<T: Decodable>(_ key: Keys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
		pid = get(.pid)
		name = get(.name)
		proj = get(.proj)
		away = get(.away)
		distinct = get(.distinct)
		cwd = get(.cwd)
		stateRaw = get(.state)
		waitingFor = get(.waitingFor)
		stale = get(.stale)
		title = get(.title)
		doing = get(.doing)
		short = get(.short)
		last = get(.last)
		ctxUsed = get(.ctxUsed)
		ctxLimit = get(.ctxLimit)
		tab = get(.tab)
		workspace = get(.workspace)
		surface = get(.surface)
		panes = get(.panes)
		deferred = get(.deferred)
		unread = get(.unread)
		toolKind = get(.toolKind)
		turns = get(.turns)
		agents = get(.agents)
		agent = get(.agent)
		palette = get(.palette)
		hueShift = get(.hueShift)
		level = get(.level)
		xp = get(.xp)
	}
}

/// The `/api/sessions` object, which is also every stream message (API.md §1).
struct SessionsSnapshot: Sendable, Decodable {
	var sessions: [Session]
	/// Server time, ms since the epoch.
	var at: Double?
	var version: String?
	var update: String?

	private enum Keys: String, CodingKey { case sessions, at, version, update }

	init(sessions: [Session], at: Double? = nil, version: String? = nil, update: String? = nil) {
		self.sessions = sessions
		self.at = at
		self.version = version
		self.update = update
	}

	init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: Keys.self)
		// Lossy: a row without an id is dropped, the rest still show.
		let rows = try c.decode([Lossy<Session>].self, forKey: .sessions)
		sessions = rows.compactMap(\.value)
		at = (try? c.decodeIfPresent(Double.self, forKey: .at)) ?? nil
		version = (try? c.decodeIfPresent(String.self, forKey: .version)) ?? nil
		update = (try? c.decodeIfPresent(String.self, forKey: .update)) ?? nil
	}

	static func decode(_ data: Data) throws -> SessionsSnapshot {
		do { return try JSONDecoder().decode(SessionsSnapshot.self, from: data) } catch {
			throw APIError.badResponse("the session list did not decode")
		}
	}
}

/// Decodes a value or nothing, so one bad element does not fail an array.
private struct Lossy<T: Decodable>: Decodable {
	let value: T?
	init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
