import Foundation
import Testing

@testable import Guildhall

/// How many tries each kind of refusal may cost (API.md §0): five wrong ones lock the
/// phone out, so every test here counts requests at the stub, not errors at the caller.
struct LatchTests {
	static let sessionsJSON = #"{"sessions":[],"at":1}"#
	static let id = SessionID("starting-42")!

	/// The passcode was changed on the Mac: the feed, the terminal poll and the history
	/// poll all find the sid dead. One `/auth` with the old code, not one each.
	@Test func everyCallerSharesOneWrongPasscodeTry() async {
		let server = StubServer()
		server.on("POST /auth", .html(401))
		server.on("GET /api/sessions", .html(401))
		server.on("GET /api/screen", .html(401))
		server.on("GET /api/transcript", .html(401))
		let (api, _) = server.api(sid: "TEST-ONLY-old")
		_ = try? await api.view("/api/sessions")
		_ = try? await ControlAPI(api).screen(sessionID: Self.id)
		_ = try? await TranscriptAPI(api).page(sessionID: Self.id)
		#expect(server.requests("POST /auth").count == 1)
		#expect(await api.signInRefusal == .wrongPasscode)
	}

	@Test func lockedPasscodeIsLatchedToo() async {
		let server = StubServer()
		server.on("POST /auth", .html(429))
		let (api, _) = server.api()
		await #expect(throws: APIError.passcodeLocked) { try await api.view("/api/sessions") }
		await #expect(throws: APIError.passcodeLocked) { try await api.view("/api/sessions") }
		#expect(server.requests("POST /auth").count == 1)
	}

	/// Try again spends exactly one more try, and a right code then gets through.
	@Test func resetSignInCostsOneTry() async throws {
		let server = StubServer()
		server.on("POST /auth", .html(401), .signedIn("TEST-ONLY-sid"))
		server.on("GET /api/sessions", .json(200, Self.sessionsJSON))
		let (api, _) = server.api()
		await #expect(throws: APIError.wrongPasscode) { try await api.view("/api/sessions") }
		await api.resetSignIn()
		#expect(try await api.view("/api/sessions").status == 200)
		#expect(server.requests("POST /auth").count == 2)
	}

	/// The reviewer's case: control was off, the person turned it on and pressed Try
	/// again. Before, the latch outlived that and nothing was sent until relaunch.
	@Test func retryLetsControlThroughAgain() async throws {
		let server = StubServer()
		server.on("GET /api/screen", .json(403, #"{"error":"control is off"}"#), .json(200, "{}"))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let control = ControlAPI(api)
		await #expect(throws: APIError.control(.off)) { try await control.screen(sessionID: Self.id) }
		await #expect(throws: APIError.control(.off)) { try await control.screen(sessionID: Self.id) }
		#expect(server.requests("GET /api/screen").count == 1)
		await api.retry()
		#expect(try await control.screen(sessionID: Self.id) == .changed(Data("{}".utf8), etag: nil))
		#expect(server.requests("GET /api/screen").count == 2)
	}

	/// One wrong control password, two callers at once (a key press over a screen
	/// read): one request reaches the gate, the other learns from its answer.
	@Test func concurrentControlCallsSpendOneTry() async {
		let server = StubServer()
		let refused = StubServer.Reply.json(401, #"{"error":"wrong control password"}"#).after(0.2)
		server.on("GET /api/screen", refused)
		server.on("POST /api/key", refused)
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let control = ControlAPI(api)
		async let read: Void = { _ = try? await control.screen(sessionID: Self.id) }()
		async let press: Void = { try? await control.key(sessionID: Self.id, key: .enter) }()
		_ = await (read, press)
		#expect(server.requests.count == 1)
		#expect(await api.controlRefusal == .wrongPassword)
	}

	/// After a reset the next control request is alone again, however many callers
	/// were already waiting: a reset costs one try, not one per caller.
	@Test func resetControlCostsOneTry() async {
		let server = StubServer()
		server.on("GET /api/screen", .json(403, #"{"error":"control is off"}"#).after(0.2))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let control = ControlAPI(api)
		_ = try? await control.screen(sessionID: Self.id)
		await api.resetControl()
		await withTaskGroup(of: Void.self) { group in
			for _ in 0..<3 { group.addTask { _ = try? await control.screen(sessionID: Self.id) } }
		}
		#expect(server.requests("GET /api/screen").count == 2)
	}

	/// Once the password has been accepted, control calls run side by side again.
	///
	/// Seen at the stub, not timed: the three reads are held unanswered, and all three
	/// must reach it while held. A wall-clock bound swings with machine load.
	@Test func acceptedPasswordLetsCallsOverlap() async throws {
		let server = StubServer()
		let hold = StubServer.Hold()
		server.on("GET /api/screen", .json(200, "{}"), StubServer.Reply.json(200, "{}").held(hold))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let control = ControlAPI(api)
		_ = try await control.screen(sessionID: Self.id)
		let reads = Task {
			await withTaskGroup(of: Void.self) { group in
				for _ in 0..<3 { group.addTask { _ = try? await control.screen(sessionID: Self.id) } }
			}
		}
		for _ in 0..<300 where server.requests("GET /api/screen").count < 4 { try await Task.sleep(for: .milliseconds(10)) }
		let together = server.requests("GET /api/screen").count
		hold.release()
		await reads.value
		#expect(together == 4, "\(together - 1) of 3 reads in flight at once")
	}

	/// A control call queued behind the gate's one request in flight is ended by its
	/// deadline (the terminal's 20 s key, 35 s send), and having given up it never goes
	/// out. The wait used to ignore cancellation: the deadline returned only when the
	/// probe did, and the key was then sent anyway.
	@Test func aDeadlineEndsACallQueuedBehindTheGate() async throws {
		let server = StubServer()
		let hold = StubServer.Hold()
		server.on("GET /api/screen", StubServer.Reply.json(200, "{}").held(hold))
		server.on("POST /api/key", .json(200, "{}"))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let control = ControlAPI(api)
		let probe = Task { _ = try? await control.screen(sessionID: Self.id) }
		for _ in 0..<300 where server.requests("GET /api/screen").isEmpty { try await Task.sleep(for: .milliseconds(10)) }
		try #require(server.requests("GET /api/screen").count == 1)
		let done = Flag()
		let ended = Task { () -> Bool in
			defer { done.set() }
			return (try? await deadline(0.2) { try await control.key(sessionID: Self.id, key: .enter) }) == nil
		}
		for _ in 0..<300 where !done.isSet { try await Task.sleep(for: .milliseconds(10)) }
		let endedWhileQueued = done.isSet
		hold.release()
		await probe.value
		#expect(endedWhileQueued, "the deadline waited for the probe")
		#expect(await ended.value, "the key call should have failed")
		#expect(server.requests("POST /api/key").isEmpty, "a call that gave up was sent")
	}

	/// A newly typed address gets the control password only after it has answered
	/// the session list, as guildhall, with this phone's sid.
	@Test func noControlHeaderBeforeTheAddressAnswersAsGuildhall() async {
		let server = StubServer()
		server.on("GET /api/sessions", StubServer.Reply(status: 200, headers: ["Content-Type": "text/html"], chunks: [Data("<html>".utf8)]))
		server.on("GET /api/screen", .json(200, "{}"))
		let (api, _) = server.api(sid: "TEST-ONLY-sid", confirmed: false)
		await #expect(throws: APIError.self) { try await ControlAPI(api).screen(sessionID: Self.id) }
		#expect(server.requests("GET /api/screen").isEmpty)
		#expect(!server.requests.contains { $0.header(APIClient.controlHeader) != nil })
	}

	@Test func controlFollowsOneConfirmingRead() async throws {
		let server = StubServer()
		server.on("GET /api/sessions", .json(200, Self.sessionsJSON))
		server.on("GET /api/screen", .json(200, "{}"))
		let (api, _) = server.api(sid: "TEST-ONLY-sid", confirmed: false)
		let control = ControlAPI(api)
		_ = try await control.screen(sessionID: Self.id)
		_ = try await control.screen(sessionID: Self.id)
		#expect(server.requests.map(\.path) == ["/api/sessions", "/api/screen", "/api/screen"])
		#expect(server.requests.first?.header(APIClient.controlHeader) == nil)
	}

	/// The feed's own read confirms the address, so the terminal costs nothing extra.
	@Test func theFeedsReadConfirmsTheAddress() async throws {
		let server = StubServer()
		server.on("GET /api/sessions", .json(200, Self.sessionsJSON))
		server.on("GET /api/screen", .json(200, "{}"))
		let (api, _) = server.api(sid: "TEST-ONLY-sid", confirmed: false)
		_ = try await api.view("/api/sessions")
		_ = try await ControlAPI(api).screen(sessionID: Self.id)
		#expect(server.requests("GET /api/sessions").count == 1)
	}

	/// Every API shares one URLSession: a session with a delegate is never freed, and
	/// one was made per settings change and per Test connection.
	@Test func everyAPISharesOneURLSession() async {
		let client = APIClient(base: URL(string: "http://stub-none.example.ts.net")!, passcode: "1234", controlPassword: "")
		let first = GuildhallAPI(client: client, store: MemorySidStore())
		let second = GuildhallAPI(client: client, store: MemorySidStore())
		#expect(first.session === second.session)
		#expect(first.session === GuildhallAPI.shared)
	}
}

/// Set once, read from anywhere: whether a task has finished, without awaiting it.
private final class Flag: @unchecked Sendable {
	private let lock = NSLock()
	private var value = false
	func set() { lock.withLock { value = true } }
	var isSet: Bool { lock.withLock { value } }
}
