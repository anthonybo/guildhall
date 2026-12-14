import Foundation

/// Another computer asking for control, as `GET /api/grants` lists it (API.md §9.3).
struct PendingGrant: Decodable, Equatable, Identifiable, Sendable {
	let id: String
	/// The address this Mac saw the request come from: the fact.
	let from: String
	/// What the asking computer calls itself: a claim, shown as "says it is …".
	let label: String
	/// The four digits the asking computer printed. The owner approves only on a match.
	let code: String
	/// What it asked for, already one of `GrantsAPI.durations`.
	let minutes: Int
	/// How long it has been waiting, when the list was read.
	let ageMs: Double
}

/// A computer that holds control now. `expires` is ms since the epoch, by the Mac's clock.
struct ActiveGrant: Decodable, Equatable, Identifiable, Sendable {
	let id: String
	let from: String
	let label: String
	let expires: Double
}

struct GrantList: Decodable, Equatable, Sendable {
	var pending: [PendingGrant]
	var active: [ActiveGrant]
}

/// The four owner routes of API.md §9.3-9.6: list, approve, deny, revoke.
///
/// All four are behind the full control gate, so they go through `GuildhallAPI.control`
/// like every other control call: the password is attached there, and the first
/// 401/403/429 from the gate is latched there and stops this, the terminal and the
/// history together. Nothing here is retried — a request with a wrong password burns
/// one of five tries, and approving twice is not something to do by accident.
struct GrantsAPI: Sendable {
	let api: GuildhallAPI

	init(_ api: GuildhallAPI) { self.api = api }

	/// The only durations the server grants; anything else is rounded down to one of
	/// these, or 60 when unusable (API.md §9).
	static let durations = [15, 60, 480]

	func list() async throws -> GrantList {
		let reply = try await api.control("/api/grants")
		guard reply.status == 200 else { throw Self.failure(reply) }
		do { return try JSONDecoder().decode(GrantList.self, from: reply.data) } catch {
			throw APIError.badResponse("a list of control requests that could not be read")
		}
	}

	/// Lets the asking computer control this Mac for `minutes`. Returns when it expires.
	@discardableResult
	func approve(id: String, minutes: Int) async throws -> Double {
		struct Body: Encodable { let id: String, minutes: Int }
		let reply = try await api.control("/api/grant/approve", method: "POST", json: try JSONEncoder().encode(Body(id: id, minutes: minutes)))
		guard reply.status == 200 else { throw Self.failure(reply) }
		struct OK: Decodable { let expires: Double }
		guard let ok = try? JSONDecoder().decode(OK.self, from: reply.data) else {
			throw APIError.badResponse("approved, but no expiry came back")
		}
		return ok.expires
	}

	func deny(id: String) async throws {
		try await post("/api/grant/deny", id: id)
	}

	func revoke(id: String) async throws {
		try await post("/api/grant/revoke", id: id)
	}

	private func post(_ path: String, id: String) async throws {
		let reply = try await api.control(path, method: "POST", json: try JSONEncoder().encode(["id": id]))
		guard reply.status == 200 else { throw Self.failure(reply) }
	}

	private static func failure(_ reply: APIResponse) -> APIError {
		.server(status: reply.status, message: reply.errorText)
	}
}
