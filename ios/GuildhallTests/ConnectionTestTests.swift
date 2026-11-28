import Foundation
import Testing

@testable import Guildhall

/// "Test connection" tells each failure apart, and costs at most one control try.
struct ConnectionTestTests {
	private func run(_ server: StubServer, control: String = "TEST-ONLY-control") async -> ConnectionResult {
		await ConnectionTest.run(server.api(control: control).0)
	}

	private func signedIn() -> StubServer {
		let server = StubServer()
		server.on("POST /auth", .signedIn("TEST-ONLY-sid"))
		server.on("GET /api/sessions", .json(200, #"{"sessions":[{"id":"starting-1"},{"id":"starting-2"}],"at":1}"#))
		return server
	}

	@Test func reachableWithBothSecrets() async {
		let server = signedIn()
		server.on("GET /api/commands", .json(200, #"{"commands":[]}"#))
		let result = await run(server)
		#expect(result == .connected(sessions: 2, control: .accepted))
		#expect(result.ok)
		#expect(server.requests("GET /api/commands").first?.header(APIClient.controlHeader) == "TEST-ONLY-control")
	}

	@Test func signsInEvenWithAStoredSession() async {
		let server = signedIn()
		server.on("GET /api/commands", .json(200, #"{"commands":[]}"#))
		_ = await ConnectionTest.run(server.api(sid: "TEST-ONLY-old").0)
		#expect(server.requests("POST /auth").count == 1)
	}

	@Test func wrongPasscode() async {
		let server = StubServer()
		server.on("POST /auth", .html(401))
		#expect(await run(server) == .wrongPasscode)
		#expect(server.requests.count == 1)
	}

	@Test(arguments: [
		(StubServer.Reply.json(401, #"{"error":"wrong control password"}"#), ControlRefusal.wrongPassword),
		(.json(403, #"{"error":"control is off"}"#), .off),
		(.json(403, #"{"error":"control is loopback or tailnet only"}"#), .notOnTailnet),
	])
	func controlProblemsAreNamed(_ reply: StubServer.Reply, _ refusal: ControlRefusal) async {
		let server = signedIn()
		server.on("GET /api/commands", reply)
		let result = await run(server)
		#expect(result == .connected(sessions: 2, control: .refused(refusal)))
		#expect(!result.ok)
		#expect(server.requests("GET /api/commands").count == 1)
	}

	@Test func noControlPasswordMeansNoControlTry() async {
		let server = signedIn()
		#expect(await run(server, control: "") == .connected(sessions: 2, control: .notSet))
		#expect(server.requests("GET /api/commands").isEmpty)
	}

	@Test func unreachable() async {
		let server = StubServer()
		server.on("POST /auth", .failure(.cannotConnectToHost))
		guard case .unreachable = await run(server) else {
			Issue.record("expected unreachable")
			return
		}
	}

	@Test func notGuildhall() async {
		let server = StubServer()
		server.on("POST /auth", .signedIn("TEST-ONLY-sid"))
		server.on("GET /api/sessions", .json(200, "<html>something else</html>"))
		guard case .serverError = await run(server) else {
			Issue.record("expected a server error")
			return
		}
	}

	/// Settings shows the verdict, then what was found, without saying "Connected" twice;
	/// a refused control password is still a connection, but one that can only watch.
	@Test func resultSplitsIntoVerdictAndDetail() {
		let fine = ConnectionResult.connected(sessions: 1, control: .accepted)
		#expect(fine.headline == "Connected")
		#expect(fine.detail == "1 session running. Control password accepted.")
		let watching = ConnectionResult.connected(sessions: 3, control: .refused(.wrongPassword))
		#expect(watching.headline == "Connected, view only")
		#expect(watching.detail == "3 sessions running. " + ControlRefusal.wrongPassword.message)
		#expect(ConnectionResult.connected(sessions: 2, control: .notSet).headline == "Connected, view only")
		#expect(ConnectionResult.wrongPasscode.headline == "Not connected")
		#expect(ConnectionResult.wrongPasscode.detail == ConnectionResult.wrongPasscode.message)
	}
}
