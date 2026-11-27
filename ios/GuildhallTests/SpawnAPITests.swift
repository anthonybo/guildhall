import Foundation
import Testing

@testable import Guildhall

/// `GET /api/projects`, `GET /api/closed` and `POST /api/spawn` (API.md "Phases 2 and 3"),
/// against a stub server. Nothing here reaches a real guildhall or starts anything.
struct SpawnAPITests {
	static let resumeID = "0b9d6a52-3c1e-4f7e-9a51-2f4c8e7d1a00"

	private func bodyObject(_ seen: StubServer.Seen?) throws -> [String: String] {
		let data = try #require(seen?.body)
		return try JSONDecoder().decode([String: String].self, from: data)
	}

	@Test func decodesProjectsAndKeepsGoodRows() async throws {
		let server = StubServer()
		server.on("GET /api/projects", .json(200, #"""
			{"projects":[{"dir":"/Users/x/projects/alpha","label":"alpha","live":true},
			{"dir":"/Users/x/projects/beta","label":"beta","live":false},
			{"label":"no dir"},{"dir":"/Users/x/projects/gamma"}]}
			"""#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let projects = try await SpawnAPI(api).projects()
		#expect(projects == [
			.init(dir: "/Users/x/projects/alpha", label: "alpha", live: true),
			.init(dir: "/Users/x/projects/beta", label: "beta", live: false),
			.init(dir: "/Users/x/projects/gamma", label: "gamma", live: false),
		])
		let seen = try #require(server.requests("GET /api/projects").first)
		#expect(seen.header(APIClient.controlHeader) == "TEST-ONLY-control")
	}

	@Test func decodesClosedWithAndWithoutTab() async throws {
		let server = StubServer()
		server.on("GET /api/closed", .json(200, #"""
			{"closed":[{"id":"\#(Self.resumeID)","cwd":"/p/a","proj":"a","at":1700000000000,"title":"fix the thing","tab":3},
			{"id":"x","cwd":"/p/b","proj":"b","at":1600000000000,"title":"older"},{"cwd":"/p/c"}]}
			"""#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let closed = try await SpawnAPI(api).closed()
		#expect(closed.count == 2)
		#expect(closed[0] == .init(id: Self.resumeID, cwd: "/p/a", proj: "a", at: 1_700_000_000_000, title: "fix the thing", tab: 3))
		#expect(closed[1].tab == nil)
	}

	@Test func projectNameRule() {
		for good in ["a", "Z9", "my-app", "my_app.v2", "x" + String(repeating: "y", count: 63)] {
			#expect(SpawnAPI.isValidProjectName(good), "\(good)")
		}
		let tooLong = "x" + String(repeating: "y", count: 64)
		for bad in ["", "-a", ".hidden", "_a", "a b", "a/b", "a..b", "..", tooLong, "café", "e\u{301}x", "a\n"] {
			#expect(!SpawnAPI.isValidProjectName(bad), "\(bad)")
		}
	}

	@Test func threeBodyShapes() async throws {
		let server = StubServer()
		server.on("POST /api/spawn", .json(200, #"{"ok":true,"workspace":"WS-1","dir":"/p/a"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let spawn = SpawnAPI(api)
		_ = try await spawn.spawn(.new(dir: "/p/a"))
		_ = try await spawn.spawn(.reopen(dir: "/p/a", id: Self.resumeID))
		_ = try await spawn.spawn(.create(name: "fresh-idea"))

		let sent = server.requests("POST /api/spawn")
		#expect(sent.count == 3)
		#expect(try bodyObject(sent[0]) == ["dir": "/p/a"])
		#expect(try bodyObject(sent[1]) == ["dir": "/p/a", "resume": Self.resumeID])
		#expect(try bodyObject(sent[2]) == ["create": "fresh-idea"])
		#expect(sent.allSatisfy { $0.timeout == 30 })
		#expect(sent.allSatisfy { $0.header(APIClient.controlHeader) == "TEST-ONLY-control" })
		#expect(sent.allSatisfy { $0.header("Content-Type") == "application/json" })
	}

	@Test func decodesStarted() async throws {
		let server = StubServer()
		server.on("POST /api/spawn",
			.json(200, #"{"ok":true,"workspace":"WS-1","surface":"SF-2","dir":"/p/a"}"#),
			.json(200, #"{"ok":true,"dir":"/p/made"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let spawn = SpawnAPI(api)
		#expect(try await spawn.spawn(.new(dir: "/p/a")) == .init(workspace: "WS-1", surface: "SF-2", dir: "/p/a"))
		// An old server: no workspace, which sends the wait to its directory fallback.
		#expect(try await spawn.spawn(.create(name: "made")) == .init(workspace: nil, dir: "/p/made"))
	}

	@Test func refusesBadInputWithoutSending() async throws {
		let server = StubServer()
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let spawn = SpawnAPI(api)
		await #expect(throws: APIError.self) { try await spawn.spawn(.create(name: "../etc")) }
		await #expect(throws: APIError.self) { try await spawn.spawn(.reopen(dir: "/p/a", id: "not-a-uuid")) }
		#expect(server.requests.isEmpty)
	}

	@Test func conflictIsAlreadyOpenAndSentOnce() async throws {
		let server = StubServer()
		server.on("POST /api/spawn", .json(409, #"{"error":"that session is already open, or opening"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		do {
			_ = try await SpawnAPI(api).spawn(.reopen(dir: "/p/a", id: Self.resumeID))
			Issue.record("a 409 must throw")
		} catch {
			#expect(SpawnAPI.isAlreadyOpen(error))
			#expect(error as? APIError == .server(status: 409, message: "that session is already open, or opening"))
		}
		#expect(server.requests("POST /api/spawn").count == 1)
	}

	/// A start that times out may have opened a tab. Sending it again could start a second
	/// session, so the one request is all there is.
	@Test func timeoutIsNotRetried() async throws {
		let server = StubServer()
		server.on("POST /api/spawn", .failure(.timedOut), .json(200, #"{"ok":true,"workspace":"WS","dir":"/p/a"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		await #expect(throws: APIError.timedOut) { try await SpawnAPI(api).spawn(.new(dir: "/p/a")) }
		#expect(server.requests("POST /api/spawn").count == 1)
	}

	@Test func serverErrorIsNotRetried() async throws {
		let server = StubServer()
		server.on("POST /api/spawn", .json(400, #"{"error":"not a directory this machine offered"}"#), .json(200, "{}"))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		await #expect(throws: APIError.server(status: 400, message: "not a directory this machine offered")) {
			try await SpawnAPI(api).spawn(.new(dir: "/p/a"))
		}
		#expect(server.requests("POST /api/spawn").count == 1)
	}

	/// The shared latch: a wrong password on the list stops the spawn without sending it.
	@Test func refusedPasswordIsLatchedAndNeverResent() async throws {
		let server = StubServer()
		server.on("GET /api/projects", .json(401, #"{"error":"wrong control password"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let spawn = SpawnAPI(api)
		await #expect(throws: APIError.control(.wrongPassword)) { try await spawn.projects() }
		await #expect(throws: APIError.control(.wrongPassword)) { try await spawn.closed() }
		await #expect(throws: APIError.control(.wrongPassword)) { try await spawn.spawn(.new(dir: "/p/a")) }
		#expect(server.requests.count == 1)
	}
}
