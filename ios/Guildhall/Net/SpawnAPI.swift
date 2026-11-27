import Foundation

/// Starting and reopening sessions, against API.md "Phases 2 and 3": `GET /api/projects`,
/// `GET /api/closed` and `POST /api/spawn`.
///
/// All three are control routes and go through `GuildhallAPI.control`, so they share the
/// terminal's control latch: one refused password here stops the screen poll too, and a
/// refusal the poll already saw fails these without sending (API.md §0.3).
///
/// `spawn` is never retried by anything in this file, and must not be by its callers:
/// each call that reaches the server opens a cmux tab and runs `claude` in it, so a
/// retry after a timeout can start a second session beside the first. The one resend
/// that can happen is inside `GuildhallAPI`, after a 401 HTML from the VIEW gate — which
/// answers before the spawn handler runs, so nothing was started.
struct SpawnAPI: Sendable {
	let api: GuildhallAPI

	init(_ api: GuildhallAPI) { self.api = api }

	/// A directory the server will start a session in (`src/data/projects.ts:33`).
	struct Project: Hashable, Sendable, Decodable, Identifiable {
		let dir: String
		let label: String
		/// A session is already running there. Starting a second one is allowed, but
		/// rarely what was meant from a phone, so it is shown.
		let live: Bool

		var id: String { dir }

		init(dir: String, label: String, live: Bool) {
			self.dir = dir
			self.label = label
			self.live = live
		}

		private enum Keys: String, CodingKey { case dir, label, live }

		init(from decoder: Decoder) throws {
			let c = try decoder.container(keyedBy: Keys.self)
			dir = try c.decode(String.self, forKey: .dir)
			// A missing label shows the folder rather than dropping a startable row.
			label = ((try? c.decodeIfPresent(String.self, forKey: .label)) ?? nil) ?? (dir as NSString).lastPathComponent
			live = ((try? c.decodeIfPresent(Bool.self, forKey: .live)) ?? nil) ?? false
		}
	}

	/// A session with a transcript and no process (`src/data/closed.ts:27-39`).
	struct ClosedSession: Hashable, Sendable, Decodable, Identifiable {
		let id: String
		let cwd: String
		let proj: String
		/// When it closed, ms since the epoch.
		let at: Double
		let title: String
		/// The cmux tab it left behind, and will reopen in. Absent: a new tab.
		let tab: Int?

		init(id: String, cwd: String, proj: String, at: Double, title: String, tab: Int? = nil) {
			self.id = id
			self.cwd = cwd
			self.proj = proj
			self.at = at
			self.title = title
			self.tab = tab
		}

		private enum Keys: String, CodingKey { case id, cwd, proj, at, title, tab }

		init(from decoder: Decoder) throws {
			let c = try decoder.container(keyedBy: Keys.self)
			// Without these two there is nothing to reopen, so the row is dropped.
			id = try c.decode(String.self, forKey: .id)
			cwd = try c.decode(String.self, forKey: .cwd)
			func get<T: Decodable>(_ key: Keys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
			proj = get(.proj) ?? (cwd as NSString).lastPathComponent
			at = get(.at) ?? 0
			title = get(.title) ?? ""
			tab = get(.tab)
		}
	}

	/// The three things `POST /api/spawn` does, one per body shape (API.md "POST /api/spawn").
	enum Request: Hashable, Sendable {
		/// An empty session in `projects[].dir`. No prompt is passed: the session is typed
		/// into afterwards, through the same guarded send as every other message.
		case new(dir: String)
		/// A closed session, by its `cwd` and `id`; the same conversation comes back.
		case reopen(dir: String, id: String)
		/// A new folder `~/projects/<name>`, then a session in it.
		case create(name: String)

		/// The directory the new session will be in, when known before the reply.
		var dir: String? {
			switch self {
			case .new(let dir), .reopen(let dir, _): dir
			case .create: nil
			}
		}

		func body() throws -> Data {
			switch self {
			case .new(let dir): return try JSONEncoder().encode(["dir": dir])
			case .reopen(let dir, let id): return try JSONEncoder().encode(["dir": dir, "resume": id])
			case .create(let name): return try JSONEncoder().encode(["create": name])
			}
		}
	}

	/// `200 { ok, workspace, surface?, dir }`: the tab exists. The session in it shows up
	/// on the feed 25-30 s later — see `SpawnWait`.
	struct Started: Hashable, Sendable, Decodable {
		/// The cmux workspace the session is in. Absent only from a server old enough
		/// not to say, which is why `SpawnWait` falls back to the directory.
		let workspace: String?
		/// Set when it went into a pane of a tab that already existed, whose other pane
		/// may hold an unrelated live session.
		let surface: String?
		let dir: String

		init(workspace: String?, surface: String? = nil, dir: String) {
			self.workspace = workspace
			self.surface = surface
			self.dir = dir
		}
	}

	/// The browser's (`web/newsession.ts`): a spawn waits for the server to see whether a
	/// trust prompt came up before answering, and `claude` is slower to start than a send.
	static let spawnTimeout: TimeInterval = 30

	/// What `createProject` accepts (`src/data/projects.ts:88-90`): one path component that
	/// cannot climb out of `~/projects` or name a hidden folder. Checked here so a typo is
	/// answered before anything is sent; the server checks again regardless.
	static func isValidProjectName(_ name: String) -> Bool {
		// ASCII first: Swift's regex matches whole Characters, and a letter with a combining
		// accent is one Character that a JavaScript regex would see as two.
		name.allSatisfy(\.isASCII) && name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.\-]{0,63}/) != nil && !name.contains("..")
	}

	/// The words the server uses for its 409, kept for a reply that carries none.
	static let alreadyOpenMessage = "That session is already open, or opening."

	/// Whether `error` is the 409 a reopen gets when that conversation is live, starting,
	/// or was reopened in the last 2 minutes. Not a failure to retry: the list was stale.
	static func isAlreadyOpen(_ error: Error) -> Bool {
		if case .server(409, _) = error as? APIError { return true }
		return false
	}

	// MARK: reads

	func projects() async throws -> [Project] {
		struct Body: Decodable { let projects: [Lossy<Project>]? }
		let reply = try await api.control("/api/projects")
		guard reply.status == 200 else { throw Self.failure(reply) }
		return try Self.decode(Body.self, reply.data, what: "the project list").projects?.compactMap(\.value) ?? []
	}

	/// At most 12, the ones still in a cmux tab first (`src/data/closed.ts:197`).
	/// A 404 is a server older than this feature, not an empty list: the caller says so.
	func closed() async throws -> [ClosedSession] {
		struct Body: Decodable { let closed: [Lossy<ClosedSession>]? }
		let reply = try await api.control("/api/closed")
		guard reply.status == 200 else { throw Self.failure(reply) }
		return try Self.decode(Body.self, reply.data, what: "the closed sessions").closed?.compactMap(\.value) ?? []
	}

	// MARK: spawn

	/// Starts the session. Sent once, whatever happens: see the type's comment.
	///
	/// `APIError.timedOut` does NOT mean nothing started — the tab may be coming up.
	/// A 409 (`isAlreadyOpen`) means refresh the list, not try again.
	func spawn(_ request: Request) async throws -> Started {
		switch request {
		case .reopen(_, let id):
			// The server refuses anything else with a 400 (`src/control.ts:194`).
			guard UUID(uuidString: id) != nil else { throw APIError.badResponse("that closed session has no usable id") }
		case .create(let name):
			guard Self.isValidProjectName(name) else { throw APIError.server(status: 400, message: Self.nameRule) }
		case .new: break
		}
		let reply = try await api.control("/api/spawn", method: "POST", json: try request.body(), timeout: Self.spawnTimeout)
		guard reply.status == 200 else { throw Self.failure(reply) }
		struct Body: Decodable { let workspace: String?, surface: String?, dir: String? }
		let body = try Self.decode(Body.self, reply.data, what: "the spawn reply")
		// `dir` is echoed by every server that has `create`; fall back to the one asked for.
		guard let dir = body.dir ?? request.dir else { throw APIError.badResponse("the spawn reply named no folder") }
		return Started(workspace: body.workspace.flatMap { $0.isEmpty ? nil : $0 }, surface: body.surface, dir: dir)
	}

	/// The server's own sentence for a bad name (`src/data/projects.ts:90`).
	static let nameRule = "use letters, digits, - _ or . (up to 64), starting with a letter or digit"

	private static func decode<T: Decodable>(_ type: T.Type, _ data: Data, what: String) throws -> T {
		do { return try JSONDecoder().decode(type, from: data) } catch { throw APIError.badResponse("\(what) did not decode") }
	}

	private static func failure(_ reply: APIResponse) -> APIError {
		.server(status: reply.status, message: reply.errorText)
	}
}

/// Decodes a value or nothing, so one bad row does not empty a list.
private struct Lossy<T: Decodable & Sendable>: Decodable, Sendable {
	let value: T?
	init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
