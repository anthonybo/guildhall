import Foundation
import Testing

@testable import Guildhall

/// Finding a just-started session on the feed (API.md "Waiting for the new session"),
/// and the sheet's model around it. Time is injected; nothing sleeps.
struct SpawnWaitTests {
	static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

	static func row(_ id: String, ws: String? = nil, surface: String? = nil, cwd: String? = nil, stale: Double? = nil) -> Session {
		var s = Session(id: id)
		s.workspace = ws
		s.surface = surface
		s.cwd = cwd
		s.stale = stale
		return s
	}

	static let a = "11111111-1111-4111-8111-111111111111"
	static let b = "22222222-2222-4222-8222-222222222222"
	static let c = "33333333-3333-4333-8333-333333333333"

	@Test func matchesWorkspaceWhateverItsCase() {
		let started = SpawnAPI.Started(workspace: "ab12-cd34", dir: "/p/a")
		let rows = [Self.row(Self.a, ws: "FFFF-0000", cwd: "/p/a"), Self.row(Self.b, ws: "AB12-CD34", cwd: "/elsewhere")]
		#expect(SpawnWait.match(started, in: rows)?.id == Self.b)
	}

	@Test func surfaceMustMatchWhenGiven() {
		let started = SpawnAPI.Started(workspace: "WS", surface: "pane-2", dir: "/p/a")
		// The other pane of the same tab holds an unrelated live session.
		let other = Self.row(Self.a, ws: "WS", surface: "PANE-1", stale: 0)
		#expect(SpawnWait.match(started, in: [other]) == nil)
		let mine = Self.row(Self.b, ws: "ws", surface: "PANE-2", stale: 900)
		#expect(SpawnWait.match(started, in: [other, mine])?.id == Self.b)
	}

	/// With a workspace to go on, a row merely in the same directory is never taken:
	/// that is how the browser once opened an unrelated session mid-conversation.
	@Test func workspaceGivenIgnoresDirectory() {
		let started = SpawnAPI.Started(workspace: "WS-NEW", dir: "/p/shared")
		let neighbor = Self.row(Self.a, ws: "WS-OLD", cwd: "/p/shared", stale: 0)
		#expect(SpawnWait.match(started, in: [neighbor]) == nil)
	}

	@Test func oldServerFallsBackToDirectoryWithATerminal() {
		let started = SpawnAPI.Started(workspace: nil, dir: "/p/a")
		let noTab = Self.row(Self.a, cwd: "/p/a", stale: 0)
		let elsewhere = Self.row(Self.b, ws: "WS", cwd: "/p/b", stale: 0)
		#expect(SpawnWait.match(started, in: [noTab, elsewhere]) == nil)
		let inTab = Self.row(Self.c, ws: "WS2", cwd: "/p/a", stale: 5)
		#expect(SpawnWait.match(started, in: [noTab, elsewhere, inTab])?.id == Self.c)
	}

	@Test func smallestStaleWins() {
		let started = SpawnAPI.Started(workspace: nil, dir: "/p/a")
		let rows = [
			Self.row(Self.a, ws: "W1", cwd: "/p/a", stale: 40_000),
			Self.row(Self.b, ws: "W2", cwd: "/p/a", stale: 300),
			Self.row(Self.c, ws: "W3", cwd: "/p/a"),
		]
		#expect(SpawnWait.match(started, in: rows)?.id == Self.b)
	}

	/// A session stuck on the folder-trust prompt is a "waiting to start" row with a
	/// `starting-<pid>` id: found, not timed out.
	@Test func waitingToStartRowCounts() {
		let wait = SpawnWait(started: .init(workspace: "WS", dir: "/p/a"), since: Self.t0)
		var row = Self.row("starting-4242", ws: "ws", stale: 0)
		row.stateRaw = "needs"
		row.short = "waiting to start"
		#expect(wait.check([row], now: Self.t0.addingTimeInterval(60)) == .found(row))
	}

	@Test func givesUpAfterSeventyFiveSeconds() {
		let wait = SpawnWait(started: .init(workspace: "WS", dir: "/p/a"), since: Self.t0)
		#expect(wait.check([], now: Self.t0.addingTimeInterval(74)) == .waiting)
		#expect(wait.check([], now: Self.t0.addingTimeInterval(75)) == .waiting)
		#expect(wait.check([], now: Self.t0.addingTimeInterval(75.5)) == .gaveUp)
		// Found wins over late.
		let row = Self.row(Self.a, ws: "WS")
		#expect(wait.check([row], now: Self.t0.addingTimeInterval(200)) == .found(row))
	}
}

/// The sheet's model against a stub server.
@MainActor
struct NewSessionModelTests {
	static let projectsJSON = #"{"projects":[{"dir":"/p/a","label":"a","live":false}]}"#
	static let closedJSON = #"{"closed":[{"id":"\#(SpawnAPITests.resumeID)","cwd":"/p/a","proj":"a","at":1,"title":"t"}]}"#

	final class Clock {
		var now = SpawnWaitTests.t0
	}

	private func model(_ server: StubServer, clock: Clock = Clock()) -> NewSessionModel {
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		return NewSessionModel(spawner: SpawnAPI(api), now: { clock.now })
	}

	@Test func loadsBothListsOneAfterTheOther() async {
		let server = StubServer()
		server.on("GET /api/projects", .json(200, Self.projectsJSON))
		server.on("GET /api/closed", .json(200, Self.closedJSON))
		let model = model(server)
		await model.load()
		#expect(model.phase == .ready)
		#expect(model.projects.count == 1)
		#expect(model.closed.count == 1)
		#expect(server.requests.map(\.path) == ["/api/projects", "/api/closed"])
	}

	@Test func oldServerSaysSoInsteadOfAnEmptyList() async {
		let server = StubServer()
		server.on("GET /api/projects", .json(200, Self.projectsJSON))
		server.on("GET /api/closed", StubServer.Reply(status: 404, chunks: [Data("Not found".utf8)]))
		let model = model(server)
		await model.load()
		#expect(model.phase == .ready)
		#expect(model.closedNote?.contains("older than the app") == true)
	}

	@Test func conflictRefreshesTheListAndSaysAlreadyOpen() async {
		let server = StubServer()
		server.on("GET /api/projects", .json(200, Self.projectsJSON))
		server.on("GET /api/closed", .json(200, Self.closedJSON), .json(200, #"{"closed":[]}"#))
		server.on("POST /api/spawn", .json(409, #"{"error":"that session is already open, or opening"}"#))
		let model = model(server)
		await model.load()
		await model.start(.reopen(dir: "/p/a", id: SpawnAPITests.resumeID), label: "Reopening a")
		#expect(model.notice?.contains("already open") == true)
		#expect(model.closed.isEmpty)
		#expect(model.waiting == nil)
		#expect(server.requests("GET /api/closed").count == 2)
		#expect(server.requests("POST /api/spawn").count == 1)
	}

	@Test func timeoutSaysItMayStillBeStartingAndDoesNotResend() async {
		let server = StubServer()
		server.on("POST /api/spawn", .failure(.timedOut))
		let model = model(server)
		await model.start(.new(dir: "/p/a"), label: "Starting in a")
		#expect(model.notice?.contains("may still be starting") == true)
		#expect(model.waiting == nil)
		#expect(model.sending == nil)
		#expect(server.requests("POST /api/spawn").count == 1)
	}

	@Test func findsTheNewSessionThenStops() async throws {
		let server = StubServer()
		server.on("POST /api/spawn", .json(200, #"{"ok":true,"workspace":"WS-9","dir":"/p/a"}"#))
		let clock = Clock()
		let model = model(server, clock: clock)
		await model.start(.new(dir: "/p/a"), label: "Starting in a")
		#expect(model.waiting != nil)
		// A second start while waiting is ignored: it would open a second tab.
		await model.start(.new(dir: "/p/a"), label: "Starting in a")
		#expect(server.requests("POST /api/spawn").count == 1)

		#expect(model.observe([SpawnWaitTests.row(SpawnWaitTests.a, ws: "WS-1")]) == nil)
		clock.now = clock.now.addingTimeInterval(30)
		let id = model.observe([SpawnWaitTests.row(SpawnWaitTests.b, ws: "ws-9", stale: 0)])
		#expect(id == SessionID(SpawnWaitTests.b))
		#expect(model.waiting == nil)
		#expect(model.observe([SpawnWaitTests.row(SpawnWaitTests.b, ws: "ws-9")]) == nil)
	}

	@Test func givesUpAndSaysToCheckTheTab() async {
		let server = StubServer()
		server.on("POST /api/spawn", .json(200, #"{"ok":true,"workspace":"WS-9","dir":"/p/a"}"#))
		let clock = Clock()
		let model = model(server, clock: clock)
		await model.start(.new(dir: "/p/a"), label: "Starting in a")
		clock.now = clock.now.addingTimeInterval(76)
		#expect(model.observe([]) == nil)
		#expect(model.waiting == nil)
		#expect(model.gaveUp?.contains("Look at its tab in cmux") == true)
	}
}
