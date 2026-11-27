import Foundation
import Testing

@testable import Guildhall

/// The sign-in and gate rules of API.md §0, against a stub server.
struct AuthTests {
	static let sessionsJSON = #"{"sessions":[],"at":1,"version":"0.0.0 · test","update":null,"client":"x"}"#

	@Test func signsInOnceThenSendsBearer() async throws {
		let server = StubServer()
		server.on("POST /auth", .signedIn("TEST-ONLY-sid.abc"))
		server.on("GET /api/sessions", .json(200, Self.sessionsJSON))
		let (api, store) = server.api()

		_ = try await api.view("/api/sessions")
		_ = try await api.view("/api/sessions")

		let auth = server.requests("POST /auth")
		#expect(auth.count == 1)
		#expect(auth.first?.bodyText == "code=1234")
		#expect(auth.first?.header("Content-Type") == "application/x-www-form-urlencoded")
		let reads = server.requests("GET /api/sessions")
		#expect(reads.count == 2)
		#expect(reads.allSatisfy { $0.header("Authorization") == "Bearer TEST-ONLY-sid.abc" })
		#expect(store.load() == "TEST-ONLY-sid.abc")
	}

	@Test func storedSessionSkipsSignIn() async throws {
		let server = StubServer()
		server.on("GET /api/sessions", .json(200, Self.sessionsJSON))
		let (api, _) = server.api(sid: "TEST-ONLY-stored")
		_ = try await api.view("/api/sessions")
		#expect(server.requests("POST /auth").isEmpty)
		#expect(server.requests.first?.header("Authorization") == "Bearer TEST-ONLY-stored")
	}

	@Test func passcodeNeverLeavesExceptToAuth() async throws {
		let server = StubServer()
		server.on("POST /auth", .signedIn("TEST-ONLY-sid"))
		server.on("GET /api/sessions", .json(200, Self.sessionsJSON))
		server.on("GET /api/screen", .json(200, "{}"))
		let (api, _) = server.api(passcode: "9876")
		_ = try await api.view("/api/sessions")
		_ = try await ControlAPI(api).screen(sessionID: SessionID("starting-42")!)
		for seen in server.requests where seen.path != "/auth" {
			#expect(!seen.bodyText.contains("9876"))
			#expect(!(seen.query ?? "").contains("9876"))
			#expect(!seen.headers.values.contains { $0.contains("9876") })
		}
	}

	@Test func controlHeaderOnlyOnControlRoutes() async throws {
		let server = StubServer()
		server.on("GET /api/sessions", .json(200, Self.sessionsJSON))
		server.on("GET /api/screen", .json(200, "{}"))
		server.on("POST /api/key", .json(200, #"{"ok":true}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let control = ControlAPI(api)
		_ = try await api.view("/api/sessions")
		_ = try await control.screen(sessionID: SessionID("starting-42")!)
		try await control.key(sessionID: SessionID("starting-42")!, key: .down)

		#expect(server.requests("GET /api/sessions").first?.header(APIClient.controlHeader) == nil)
		#expect(server.requests("GET /api/screen").first?.header(APIClient.controlHeader) == "TEST-ONLY-control")
		let key = try #require(server.requests("POST /api/key").first)
		#expect(key.header(APIClient.controlHeader) == "TEST-ONLY-control")
		#expect(key.header("Authorization") == "Bearer TEST-ONLY-sid")
		#expect(key.bodyText.contains(#""key":"down""#))
	}

	@Test func expiredSessionSignsInAgainOnce() async throws {
		let server = StubServer()
		server.on("GET /api/sessions", .html(401), .json(200, Self.sessionsJSON))
		server.on("POST /auth", .signedIn("TEST-ONLY-new"))
		let (api, store) = server.api(sid: "TEST-ONLY-old")

		let reply = try await api.view("/api/sessions")

		#expect(reply.status == 200)
		#expect(server.requests("POST /auth").count == 1)
		let reads = server.requests("GET /api/sessions")
		#expect(reads.map { $0.header("Authorization") } == ["Bearer TEST-ONLY-old", "Bearer TEST-ONLY-new"])
		#expect(store.load() == "TEST-ONLY-new")
	}

	@Test func stillSignedOutAfterOneRetryStops() async throws {
		let server = StubServer()
		server.on("GET /api/sessions", .html(401))
		server.on("POST /auth", .signedIn("TEST-ONLY-new"))
		let (api, _) = server.api(sid: "TEST-ONLY-old")

		await #expect(throws: APIError.signedOut) { try await api.view("/api/sessions") }
		#expect(server.requests("POST /auth").count == 1)
		#expect(server.requests("GET /api/sessions").count == 2)
	}

	@Test func wrongPasscodeIsNotRetried() async throws {
		let server = StubServer()
		server.on("POST /auth", .html(401))
		let (api, _) = server.api()
		await #expect(throws: APIError.wrongPasscode) { try await api.view("/api/sessions") }
		await #expect(throws: APIError.wrongPasscode) { try await api.view("/api/sessions") }
		// One sign-in per call the caller made, never a loop inside one call.
		#expect(server.requests("POST /auth").count == 2)
		#expect(server.requests("GET /api/sessions").isEmpty)
	}

	@Test func lockedPasscodeSaysLocked() async throws {
		let server = StubServer()
		server.on("POST /auth", .html(429))
		let (api, _) = server.api()
		await #expect(throws: APIError.passcodeLocked) { try await api.signIn() }
	}

	@Test(arguments: [
		(StubServer.Reply.json(401, #"{"error":"wrong control password"}"#), ControlRefusal.wrongPassword),
		(.json(429, #"{"error":"too many wrong tries, wait 30s"}"#), .locked("too many wrong tries, wait 30s")),
		(.json(403, #"{"error":"control is off"}"#), .off),
		(.json(403, #"{"error":"control is loopback or tailnet only"}"#), .notOnTailnet),
	])
	func controlRefusalStopsAllControlTraffic(_ reply: StubServer.Reply, _ refusal: ControlRefusal) async throws {
		let server = StubServer()
		server.on("GET /api/screen", reply)
		server.on("POST /api/send", .json(200, #"{"ok":true}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let control = ControlAPI(api)
		let id = SessionID("starting-42")!

		await #expect(throws: APIError.control(refusal)) { try await control.screen(sessionID: id) }
		// Latched: neither another read nor a send goes out with the same password.
		await #expect(throws: APIError.control(refusal)) { try await control.screen(sessionID: id) }
		await #expect(throws: APIError.control(refusal)) {
			_ = try await control.send(sessionID: id, text: "hello", key: ControlAPI.newSendKey())
		}
		#expect(server.requests("GET /api/screen").count == 1)
		#expect(server.requests("POST /api/send").isEmpty)
		#expect(server.requests("POST /auth").isEmpty, "a control refusal is not a reason to sign in again")
	}

	@Test func htmlUnauthorizedOnControlReadSignsInNotLatches() async throws {
		let server = StubServer()
		server.on("GET /api/screen", .html(401), .json(200, "{}"))
		server.on("POST /auth", .signedIn("TEST-ONLY-new"))
		let (api, _) = server.api(sid: "TEST-ONLY-old")
		let screen = try await ControlAPI(api).screen(sessionID: SessionID("starting-42")!)
		#expect(screen == .changed(Data("{}".utf8), etag: nil))
		#expect(await api.controlRefusal == nil)
		#expect(server.requests("POST /auth").count == 1)
	}

	@Test func screenSendsEtagAndReadsNotModified() async throws {
		let server = StubServer()
		server.on("GET /api/screen", StubServer.Reply(status: 304))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let id = SessionID("3f2504e0-4f89-11d3-9a0c-0305e82c3301")!
		let screen = try await ControlAPI(api).screen(sessionID: id, pane: "PANE-1", etag: "\"abc\"")
		#expect(screen == .unchanged)
		let seen = try #require(server.requests.first)
		#expect(seen.header("If-None-Match") == "\"abc\"")
		#expect(seen.query?.contains("id=\(id.rawValue)") == true)
		#expect(seen.query?.contains("pane=PANE-1") == true)
	}

	@Test func sendCarriesKeyWithLongTimeout() async throws {
		let server = StubServer()
		server.on("POST /api/send", .json(200, #"{"ok":true,"note":"queued — behind a job"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let key = ControlAPI.newSendKey()
		let note = try await ControlAPI(api).send(sessionID: SessionID("starting-42")!, text: "run the tests", key: key)
		#expect(note == "queued — behind a job")
		let seen = try #require(server.requests.first)
		#expect(seen.timeout == 35)
		let body = try JSONDecoder().decode([String: String].self, from: seen.body ?? Data())
		#expect(body == ["id": "starting-42", "text": "run the tests", "key": key])
		#expect(key.count == 32 && key.allSatisfy(\.isHexDigit))
		#expect(ControlAPI.newSendKey() != key)
	}

	@Test(arguments: ["", "   ", "two\nlines", "two\rlines", "crlf\r\nline"])
	func sendRefusesWhatTheServerWouldBeforeSending(_ text: String) async {
		let server = StubServer()
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		await #expect(throws: APIError.self) {
			_ = try await ControlAPI(api).send(sessionID: SessionID("starting-42")!, text: text, key: ControlAPI.newSendKey())
		}
		#expect(server.requests.isEmpty)
	}

	@Test func timeoutIsReportedAsTimeout() async {
		let server = StubServer()
		server.on("POST /api/send", .failure(.timedOut))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		await #expect(throws: APIError.timedOut) {
			_ = try await ControlAPI(api).send(sessionID: SessionID("starting-42")!, text: "hi", key: ControlAPI.newSendKey())
		}
	}

	@Test(arguments: [
		("gh_sid=abc.def; Path=/; HttpOnly", "abc.def"),
		("other=1, gh_sid=abc.def; Path=/", "abc.def"),
		("gh_sid=a%2Eb; Path=/", "a.b"),
		("other=1; Path=/", nil),
		("gh_sid=; Path=/", nil),
	] as [(String, String?)])
	func readsTheSidFromSetCookie(_ header: String, _ sid: String?) {
		#expect(GuildhallAPI.sid(fromSetCookie: header) == sid)
	}
}
