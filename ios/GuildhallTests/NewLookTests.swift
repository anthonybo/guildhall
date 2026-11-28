import Foundation
import Testing

@testable import Guildhall

/// "New Character": `POST /api/look` against a stub server, the backend's mapping of its
/// failures, and the terminal model that drives the menu item and the title.
struct NewLookTests {
	static let id = SessionID("3f2504e0-4f89-11d3-9a0c-0305e82c3301")!

	// MARK: ControlAPI.newLook

	@Test func postsTheIdWithTheControlPasswordAndReturnsTheLook() async throws {
		let server = StubServer()
		server.on("POST /api/look", .json(200, #"{"ok":true,"palette":4,"hueShift":110}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")

		let look = try await ControlAPI(api).newLook(sessionID: Self.id)

		#expect(look.palette == 4 && look.hueShift == 110)
		let seen = try #require(server.requests("POST /api/look").first)
		#expect(seen.header(APIClient.controlHeader) == "TEST-ONLY-control")
		#expect(seen.header("Authorization") == "Bearer TEST-ONLY-sid")
		let body = try JSONDecoder().decode([String: String].self, from: seen.body ?? Data())
		#expect(body == ["id": Self.id.rawValue])
	}

	@Test func anEndedSessionIsA404AndNotRetried() async throws {
		let server = StubServer()
		server.on("POST /api/look", .json(404, #"{"error":"no such session"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		await #expect(throws: APIError.server(status: 404, message: "no such session")) {
			_ = try await ControlAPI(api).newLook(sessionID: Self.id)
		}
		#expect(server.requests("POST /api/look").count == 1)
	}

	@Test func aWrongPasswordIsLatchedAndNeverSentAgain() async throws {
		let server = StubServer()
		server.on("POST /api/look", .json(401, #"{"error":"wrong control password"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let control = ControlAPI(api)
		await #expect(throws: APIError.control(.wrongPassword)) { _ = try await control.newLook(sessionID: Self.id) }
		await #expect(throws: APIError.control(.wrongPassword)) { _ = try await control.newLook(sessionID: Self.id) }
		#expect(server.requests("POST /api/look").count == 1)
	}

	@Test func aTimeoutIsNotRetried() async throws {
		// Each request is a new random look; a repeat after a lost reply would change it twice.
		let server = StubServer()
		server.on("POST /api/look", .failure(.timedOut))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		await #expect(throws: APIError.timedOut) { _ = try await ControlAPI(api).newLook(sessionID: Self.id) }
		#expect(server.requests("POST /api/look").count == 1)
	}

	// MARK: ControlBackend

	@Test func theBackendSendsItAndMapsRefusalsForTheScreen() async throws {
		let server = StubServer()
		server.on("POST /api/look", .json(200, #"{"ok":true,"palette":1,"hueShift":55}"#), .json(404, #"{"error":"no such session"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let backend = ControlBackend(control: ControlAPI(api))

		let look = try await backend.newLook(sessionID: Self.id.rawValue)
		#expect(look.palette == 1 && look.hueShift == 55)
		await #expect(throws: TerminalError.sessionGone("no such session")) { _ = try await backend.newLook(sessionID: Self.id.rawValue) }

		let refused = StubServer()
		refused.on("POST /api/look", .json(401, #"{"error":"wrong control password"}"#))
		let (other, _) = refused.api(sid: "TEST-ONLY-sid")
		await #expect(throws: TerminalError.self) { _ = try await ControlBackend(control: ControlAPI(other)).newLook(sessionID: Self.id.rawValue) }
		do {
			_ = try await ControlBackend(control: ControlAPI(other)).newLook(sessionID: Self.id.rawValue)
		} catch let e as TerminalError {
			#expect(e.stopsPolling, "a refused password must stop the screen, not become a note")
		}
	}

	// MARK: TerminalModel

	@MainActor @Test func theTitleWearsTheNewLookUntilTheFeedSaysOtherwise() async throws {
		let backend = FakeTerminalBackend()
		let m = TerminalModelTests.model(backend)
		let old = CharacterLook(standing: 3, hueShift: 0)

		await m.changeLook(from: old)

		#expect(await backend.lookCalls == 1)
		#expect(m.looksChanged == 1)
		#expect(m.note == nil)
		// The fake answers palette 1, hue 0 for its first call.
		let shown = try #require(m.titleLook(old))
		#expect(shown.palette == 1 && shown.hueShift == 0)
		// The feed caught up — or somebody changed it again from the browser: the feed wins.
		let later = CharacterLook(standing: 5, hueShift: 55)
		#expect(m.titleLook(later) == later)
		#expect(m.titleLook(nil) == nil)
	}

	@MainActor @Test func anEndedSessionIsANoteAndTheScreenCarriesOn() async throws {
		let backend = FakeTerminalBackend()
		await backend.setLookError(.sessionGone("That session has ended."))
		let m = TerminalModelTests.model(backend)
		let old = CharacterLook(standing: 3)

		await m.changeLook(from: old)

		#expect(m.note == "That session has ended.")
		#expect(!m.halted)
		#expect(m.looksChanged == 0)
		#expect(m.titleLook(old) == old)
	}

	@MainActor @Test func aRefusedPasswordStopsTheScreenAndTheNextPressSendsNothing() async throws {
		let backend = FakeTerminalBackend()
		await backend.setLookError(.unauthorized("The control password was not accepted."))
		let m = TerminalModelTests.model(backend)

		await m.changeLook(from: CharacterLook(standing: 0))
		await m.changeLook(from: CharacterLook(standing: 0))

		#expect(m.status == .stopped(.unauthorized("The control password was not accepted.")))
		#expect(await backend.lookCalls == 1)
	}
}
