import Foundation

/// The two control routes the message box uses: `/api/upload` and `/api/commands`
/// (API.md "Phases 2 and 3").
///
/// The same thin layer as `ControlAPI`, over the same `GuildhallAPI.control`: the
/// session id and control password are attached there, and the first 401/403/429 is
/// latched there, so after one refusal these fail at once without sending, and a
/// refusal seen here also stops the screen poll (API.md §0.3).
struct ComposerAPI: Sendable {
	let api: GuildhallAPI

	init(_ api: GuildhallAPI) { self.api = api }

	// MARK: POST /api/upload

	/// The server's limit (`src/upload.ts:23`). Refused here rather than sent: past it
	/// the server cuts the connection mid-body, which reads on the phone as a network
	/// failure instead of the 413 that explains it.
	static let maxUploadBytes = 10 * 1024 * 1024
	/// Per try. A request's timeout is the longest it may sit idle, not its whole
	/// length, so this is the wait for a stalled tailnet link, not for a slow one.
	static let uploadTimeout: TimeInterval = 60

	/// Saves `image` on the Mac and returns its absolute path there, to put in a
	/// message (`src/serve/control.ts:250-268`).
	///
	/// The body is the raw bytes; the server sniffs the type from them and ignores the
	/// content-type header (`src/upload.ts:33-45`). It goes as `json:` because that is
	/// `GuildhallAPI.control`'s only body, so the header says JSON over image bytes;
	/// the server never reads it, and a route that did would need its own body option.
	///
	/// Tried a second time only after `APIError.timedOut`: the worst a repeat can do is
	/// save a second copy that the server prunes within a week. Never after a reply —
	/// a 4xx says the same thing twice, and a refused password is latched, not resent.
	func upload(_ image: Data) async throws -> String {
		guard image.count <= Self.maxUploadBytes else {
			throw APIError.server(status: 413, message: "image too large, the limit is 10MB")
		}
		do {
			return try await uploadOnce(image)
		} catch APIError.timedOut {
			return try await uploadOnce(image)
		}
	}

	private func uploadOnce(_ image: Data) async throws -> String {
		// The server sniffs the bytes and ignores this; it is here so the request says what it is.
		let type = ImagePrep.kind(of: image).map { "image/\($0.rawValue)" } ?? "application/octet-stream"
		let reply = try await api.control("/api/upload", method: "POST", json: image, timeout: Self.uploadTimeout,
		                                  headers: ["Content-Type": type])
		guard reply.status == 200 else { throw Self.failure(reply) }
		struct OK: Decodable { let path: String? }
		guard let path = (try? JSONDecoder().decode(OK.self, from: reply.data))?.path, !path.isEmpty else {
			throw APIError.badResponse("the upload was accepted but no path came back")
		}
		return path
	}

	// MARK: GET /api/commands

	struct Command: Decodable, Sendable, Equatable {
		let name: String
		let description: String
		let scope: String

		init(from decoder: Decoder) throws {
			let c = try decoder.container(keyedBy: CodingKeys.self)
			name = try c.decode(String.self, forKey: .name)
			// Optional on the wire as far as this app is concerned: a missing hint is a row
			// without one, not a list that fails to load.
			description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
			scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? ""
		}

		private enum CodingKeys: String, CodingKey { case name, description, scope }
	}

	/// The slash commands this machine has, plus the project's own when `sessionID` is
	/// given. The browser asks once per terminal open (`web/slashmenu.ts:134`).
	func commands(sessionID: SessionID?) async throws -> [Command] {
		let query = sessionID.map { [URLQueryItem(name: "id", value: $0.rawValue)] } ?? []
		let reply = try await api.control("/api/commands", query: query)
		guard reply.status == 200 else { throw Self.failure(reply) }
		return try Self.decodeCommands(reply.data)
	}

	/// `{ commands: [...] }`. A reply without the list is an empty list, as in the
	/// browser (`web/slashmenu.ts:135`); one entry without a name is dropped, not fatal.
	static func decodeCommands(_ data: Data) throws -> [Command] {
		struct Lenient: Decodable {
			let value: Command?
			init(from decoder: Decoder) { value = try? Command(from: decoder) }
		}
		struct Body: Decodable { let commands: [Lenient]? }
		do {
			return try JSONDecoder().decode(Body.self, from: data).commands?.compactMap(\.value) ?? []
		} catch {
			throw APIError.badResponse("the command list could not be read")
		}
	}

	private static func failure(_ reply: APIResponse) -> APIError {
		.server(status: reply.status, message: reply.errorText)
	}
}
