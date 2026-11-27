import Foundation

/// What "Test connection" found, in terms a person can act on.
enum ConnectionResult: Equatable, Sendable {
	/// Signed in and read the session list; `control` is what the control gate said.
	case connected(sessions: Int, control: ControlCheck)
	case wrongPasscode
	case passcodeLocked
	case missingPasscode
	case serverError(String)
	case blockedByTransportSecurity
	case unreachable(String)

	enum ControlCheck: Equatable, Sendable {
		case accepted
		/// No control password entered, so it was not tried.
		case notSet
		case refused(ControlRefusal)
		/// Something else went wrong reading a control route.
		case failed(String)
	}

	var ok: Bool {
		guard case .connected(_, let control) = self else { return false }
		return control == .accepted || control == .notSet
	}

	var message: String {
		switch self {
		case .connected(let count, let control):
			let reached = "Connected. Passcode accepted; \(count) \(count == 1 ? "session" : "sessions") running."
			switch control {
			case .accepted: return reached + " Control password accepted."
			case .notSet: return reached + " No control password entered, so the terminal is view-only."
			case .refused(let refusal): return reached + " " + refusal.message
			case .failed(let why): return reached + " Control could not be checked: \(why)"
			}
		case .wrongPasscode: return APIError.wrongPasscode.message
		case .passcodeLocked: return APIError.passcodeLocked.message
		case .missingPasscode: return "Enter the passcode to test the connection."
		case .serverError(let why): return why
		case .blockedByTransportSecurity: return APIError.blockedByTransportSecurity.message
		case .unreachable(let why): return "Could not reach the server: \(why)"
		}
	}

	static func from(_ error: APIError) -> ConnectionResult {
		switch error {
		case .wrongPasscode, .signedOut: .wrongPasscode
		case .passcodeLocked: .passcodeLocked
		case .notConfigured: .missingPasscode
		case .blockedByTransportSecurity: .blockedByTransportSecurity
		case .unreachable(let why): .unreachable(why)
		case .timedOut: .unreachable("it did not answer in time")
		default: .serverError(error.message)
		}
	}
}

enum ConnectionTest {
	/// The control route the test reads: behind the view session AND the control
	/// password, runs the whole control gate (off, tailnet, lockout, password), and
	/// unlike the screen it does not need cmux or a session (`src/serve/reads.ts:185-195`).
	static let controlPath = "/api/commands"

	/// Signs in afresh, reads the list, then checks the control password once.
	///
	/// Signs in even when a session id is stored: an old id stays valid after the
	/// passcode field is changed to something wrong, so reusing it would report a
	/// wrong passcode as fine. The control check runs only when a password is
	/// entered, because a wrong one is a failed try (API.md §0.3) and a test should
	/// cost at most one.
	static func run(_ api: GuildhallAPI) async -> ConnectionResult {
		guard !api.client.passcode.isEmpty else { return .missingPasscode }
		let count: Int
		do {
			try await api.signIn()
			let reply = try await api.view("/api/sessions")
			guard reply.status == 200 else {
				return .serverError(APIError.server(status: reply.status, message: reply.errorText).message)
			}
			guard let snapshot = try? SessionsSnapshot.decode(reply.data) else {
				return .serverError("The server answered, but not with a session list. Is this the guildhall port?")
			}
			count = snapshot.sessions.count
		} catch let error as APIError {
			return .from(error)
		} catch {
			return .unreachable(error.localizedDescription)
		}
		guard !api.client.controlPassword.isEmpty else { return .connected(sessions: count, control: .notSet) }
		// The person pressed Test after (presumably) fixing the password, so a refusal
		// latched earlier must not answer for the server.
		await api.resetControl()
		do {
			let reply = try await api.control(controlPath)
			guard reply.status == 200 else {
				let error = APIError.server(status: reply.status, message: reply.errorText)
				return .connected(sessions: count, control: .failed(error.message))
			}
			return .connected(sessions: count, control: .accepted)
		} catch APIError.control(let refusal) {
			return .connected(sessions: count, control: .refused(refusal))
		} catch let error as APIError {
			return .connected(sessions: count, control: .failed(error.message))
		} catch {
			return .connected(sessions: count, control: .failed(error.localizedDescription))
		}
	}
}
