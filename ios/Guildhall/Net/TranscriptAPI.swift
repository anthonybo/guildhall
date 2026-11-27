import Foundation

/// The history routes, against API.md "Phases 2 and 3": a session's conversation read
/// back from its transcript on the Mac, and the pictures in it.
///
/// Control-gated like the screen, and for a stronger reason (`src/serve/reads.ts:95`):
/// a screen is what a session shows now, this is everything it has ever said. So it
/// goes through `GuildhallAPI.control` like `ControlAPI` does, and shares its latch — a
/// refusal seen here also stops the terminal's poll, and the reverse. Never retried on
/// a refusal: every request carrying a wrong password burns one of five tries.
struct TranscriptAPI: Sendable {
	let api: GuildhallAPI

	init(_ api: GuildhallAPI) { self.api = api }

	/// The browser's deadlines (`web/transcript.ts:182,251`): a page can mean walking
	/// back through megabytes of a file the size of 124 MB, an update is small.
	static let pageTimeout: TimeInterval = 20
	static let updateTimeout: TimeInterval = 15

	/// The newest page, or with `before` the page before that cursor.
	func page(sessionID: SessionID, before: Int? = nil) async throws -> TranscriptPage {
		var query = [URLQueryItem(name: "id", value: sessionID.rawValue)]
		if let before { query.append(URLQueryItem(name: "before", value: String(before))) }
		let reply = try await api.control("/api/transcript", query: query, timeout: Self.pageTimeout)
		guard reply.status == 200 else { throw Self.failure(reply) }
		do { return try JSONDecoder().decode(TranscriptPage.self, from: reply.data) } catch {
			throw APIError.badResponse("a history page that could not be read")
		}
	}

	/// What the session wrote after `end` (the newest page's `end`, then each update's).
	func since(sessionID: SessionID, end: Int) async throws -> TranscriptUpdate {
		let query = [URLQueryItem(name: "id", value: sessionID.rawValue), URLQueryItem(name: "after", value: String(end))]
		let reply = try await api.control("/api/transcript", query: query, timeout: Self.updateTimeout)
		guard reply.status == 200 else { throw Self.failure(reply) }
		do { return try TranscriptUpdate.decode(reply.data) } catch {
			throw APIError.badResponse("a history update that could not be read")
		}
	}

	/// The bytes of one picture in the conversation, by an entry's `image` reference.
	func image(sessionID: SessionID, ref: String) async throws -> Data {
		let query = [URLQueryItem(name: "id", value: sessionID.rawValue), URLQueryItem(name: "ref", value: ref)]
		let reply = try await api.control("/api/history-image", query: query, timeout: Self.pageTimeout)
		guard reply.status == 200 else { throw Self.failure(reply) }
		return reply.data
	}

	private static func failure(_ reply: APIResponse) -> APIError {
		.server(status: reply.status, message: reply.errorText)
	}
}
