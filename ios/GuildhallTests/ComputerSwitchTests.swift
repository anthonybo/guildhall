import Foundation
import Testing

@testable import Guildhall

/// Two computers at once, against two stub servers: switching the feed, keeping each
/// computer's control latch to itself, and control requests from both.
@MainActor
struct ComputerSwitchTests {
	static let sessionsJSON = #"{"sessions":[{"id":"starting-1"}],"at":1}"#
	static let refused = StubServer.Reply.json(401, #"{"error":"wrong control password"}"#)
	static let screen = SessionID("starting-42")!

	/// The app's pool, with in-memory sids and the stub session.
	static func pool() -> Connections {
		Connections { c in GuildhallAPI(client: c.client, store: MemorySidStore("TEST-ONLY-sid"), session: StubServer.session(), viewConfirmed: true) }
	}

	static func link(_ server: StubServer, control: String = "TEST-ONLY-control") -> Connection {
		Connection(computer: UUID(), client: APIClient(base: server.base, passcode: "1234", controlPassword: control))
	}

	static func until(_ what: String, _ condition: () -> Bool) async throws {
		for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
		#expect(condition(), "timed out waiting for \(what)")
	}

	// MARK: The latch is per computer

	/// The owner's case: the PC refuses the password. The PC stops; the Mac's terminal
	/// carries on. The latch lives in each computer's own API.
	@Test func aRefusalOnOneComputerDoesNotStopAnother() async throws {
		let mac = StubServer(), pc = StubServer()
		mac.on("GET /api/screen", .json(200, "{}"))
		pc.on("GET /api/screen", Self.refused)
		let pool = Self.pool()
		let macAPI = pool.api(Self.link(mac)), pcAPI = pool.api(Self.link(pc))

		await #expect(throws: APIError.control(.wrongPassword)) { try await ControlAPI(pcAPI).screen(sessionID: Self.screen) }
		await #expect(throws: APIError.control(.wrongPassword)) { try await ControlAPI(pcAPI).screen(sessionID: Self.screen) }
		#expect(pc.requests("GET /api/screen").count == 1, "the PC's refusal is latched")

		#expect(try await ControlAPI(macAPI).screen(sessionID: Self.screen) == .changed(Data("{}".utf8), etag: nil))
		#expect(try await ControlAPI(macAPI).screen(sessionID: Self.screen) == .changed(Data("{}".utf8), etag: nil))
		#expect(mac.requests("GET /api/screen").count == 2, "the Mac kept going")
		#expect(await macAPI.controlRefusal == nil)
	}

	/// The other half: every screen on ONE computer shares its latch, so the Control
	/// requests section and the terminal on the PC stop together, as before computers.
	@Test func oneComputerIsOneAPIUntilItsCredentialsChange() async throws {
		let pc = StubServer()
		pc.on("GET /api/grants", Self.refused)
		pc.on("GET /api/screen", .json(200, "{}"))
		let pool = Self.pool()
		let link = Self.link(pc)
		#expect(pool.api(link) === pool.api(link))
		await #expect(throws: APIError.control(.wrongPassword)) { try await GrantsAPI(pool.api(link)).list() }
		await #expect(throws: APIError.control(.wrongPassword)) { try await ControlAPI(pool.api(link)).screen(sessionID: Self.screen) }
		#expect(pc.requests("GET /api/screen").isEmpty, "the terminal stopped with the grants poll")

		// A new password is a new API with a clear latch, as a settings change always was.
		let refusedAPI = pool.api(link)
		let fixed = Connection(computer: link.computer, client: APIClient(base: pc.base, passcode: "1234", controlPassword: "TEST-ONLY-new"))
		#expect(pool.api(fixed) !== refusedAPI)
		#expect(await pool.api(fixed).controlRefusal == nil)
		_ = try await ControlAPI(pool.api(fixed)).screen(sessionID: Self.screen)
		#expect(pc.requests("GET /api/screen").first?.header(APIClient.controlHeader) == "TEST-ONLY-new")
	}

	// MARK: Switching

	/// Switching stops the old computer's feed and starts the new one's: after the
	/// switch nothing more reaches the old server.
	@Test func switchingStopsTheOldFeedAndStartsTheNew() async throws {
		let mac = StubServer(), pc = StubServer()
		for server in [mac, pc] {
			server.on("GET /api/stream", .failure(.cannotConnectToHost))
			server.on("GET /api/sessions", .json(200, Self.sessionsJSON))
		}
		let store = SessionStore(connections: Self.pool())
		store.configure(connection: Self.link(mac))
		try await Self.until("the Mac read") { !mac.requests("GET /api/sessions").isEmpty }
		let macLink = store.connection

		let pcLink = Self.link(pc)
		store.configure(connection: pcLink)
		#expect(store.connection == pcLink)
		#expect(store.sessions.isEmpty, "the Mac's list is not shown as the PC's")
		let macSeen = mac.requests.count
		try await Self.until("the PC read") { !pc.requests("GET /api/sessions").isEmpty }
		try await Task.sleep(for: .milliseconds(1500))
		#expect(mac.requests.count == macSeen, "the Mac was still being read after switching away")
		#expect(store.connection != macLink)
		store.setActive(false)
	}

	// MARK: Control requests from both

	static func grantsReply(code: String, id: String) -> StubServer.Reply {
		.json(200, #"{"pending":[{"id":"\#(id)","from":"192.0.2.9","label":"mac-mini","code":"\#(code)","minutes":60,"ageMs":1000}],"active":[]}"#)
	}

	@Test func requestsFromTwoComputersAndApproveGoesToTheRightOne() async throws {
		let mac = StubServer(), pc = StubServer()
		let macID = "11111111111111111111111111111111", pcID = "22222222222222222222222222222222"
		mac.on("GET /api/grants", Self.grantsReply(code: "1111", id: macID))
		pc.on("GET /api/grants", Self.grantsReply(code: "2222", id: pcID))
		pc.on("POST /api/grant/approve", .json(200, #"{"ok":true,"expires":1797267465609}"#))
		let pool = Self.pool()
		let macComputer = Computer(name: "Mac", address: mac.base.absoluteString)
		let pcComputer = Computer(name: "PC", address: pc.base.absoluteString)
		let board = GrantsBoard(sections: [
			.init(computer: macComputer, address: mac.base.absoluteString, model: GrantsModel(api: GrantsAPI(pool.api(Self.link(mac))))),
			.init(computer: pcComputer, address: pc.base.absoluteString, model: GrantsModel(api: GrantsAPI(pool.api(Self.link(pc))))),
		])
		for s in board.sections { await s.model.refresh() }
		#expect(board.sections.map { $0.model.list.pending.map(\.code) } == [["1111"], ["2222"]])
		#expect(board.pendingCount == 2)

		let pcSection = try #require(board.sections.last)
		await pcSection.model.approve(try #require(pcSection.model.list.pending.first))
		#expect(mac.requests("POST /api/grant/approve").isEmpty, "approved on the wrong computer")
		let sent = try #require(pc.requests("POST /api/grant/approve").first)
		#expect(sent.bodyText.contains(pcID))
	}

	/// A link to the PC shows and polls the PC only, until the person asks for all.
	@Test func aLinkFocusesItsComputer() async throws {
		let mac = StubServer(), pc = StubServer()
		mac.on("GET /api/grants", Self.grantsReply(code: "1111", id: "a"))
		pc.on("GET /api/grants", Self.grantsReply(code: "2222", id: "b"))
		let pool = Self.pool()
		let sleep: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }
		let macSection = GrantsBoard.Section(computer: Computer(name: "Mac", address: mac.base.absoluteString), address: "",
		                                      model: GrantsModel(api: GrantsAPI(pool.api(Self.link(mac))), sleep: sleep))
		let pcSection = GrantsBoard.Section(computer: Computer(name: "PC", address: pc.base.absoluteString), address: "",
		                                     model: GrantsModel(api: GrantsAPI(pool.api(Self.link(pc))), sleep: sleep))
		let board = GrantsBoard(sections: [macSection, pcSection], focus: HostPort(link: "\(pc.host.uppercased()):4319"))
		#expect(board.shown.map(\.id) == [pcSection.id])
		board.setVisible(true)
		try await Self.until("the PC read") { !pc.requests("GET /api/grants").isEmpty }
		try await Task.sleep(for: .milliseconds(200))
		#expect(mac.requests("GET /api/grants").isEmpty, "the Mac was polled though the link named the PC")
		board.showAll(visible: true)
		try await Self.until("the Mac read") { !mac.requests("GET /api/grants").isEmpty }
		board.setVisible(false)
		#expect(!macSection.model.polling && !pcSection.model.polling)
	}
}
