import Foundation

/// `POST /api/look`: a different character for one session (API.md "POST /api/look").
///
/// Beside `ControlAPI` rather than in it, because it is the one control route that does
/// not touch the terminal: the server picks a look from its own list and needs no cmux,
/// so it works while the terminal cannot be read. Same rules as every other control
/// route, all of them `GuildhallAPI.control`'s: the password is attached there and the
/// first 401/403/429 is latched there.
extension ControlAPI {
	/// Asks the server for a look no other live session is wearing, and returns it. The
	/// server keeps it for the session's life and every client draws it from the next feed
	/// push; the return value is only so this screen can show it before that push.
	///
	/// **Never retried**, not even after a timeout. Each request is a new random look, so a
	/// repeat after a lost reply would change it twice — harmless, but not what was asked —
	/// and the person can simply press again.
	func newLook(sessionID: SessionID) async throws -> (palette: Int, hueShift: Int) {
		let body = try JSONEncoder().encode(["id": sessionID.rawValue])
		let reply = try await api.control("/api/look", method: "POST", json: body)
		guard reply.status == 200 else { throw APIError.server(status: reply.status, message: reply.errorText) }
		struct OK: Decodable { let palette: Int, hueShift: Int }
		guard let ok = try? JSONDecoder().decode(OK.self, from: reply.data) else {
			throw APIError.badResponse("the new character was accepted but did not come back")
		}
		return (ok.palette, ok.hueShift)
	}
}
