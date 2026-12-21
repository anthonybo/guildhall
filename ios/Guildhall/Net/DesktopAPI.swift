import Foundation

/// The desktop view and the process list (API.md "Desktop"): a computer's screen as
/// JPEG pictures, the programs running in its owner's session, and ending one.
///
/// All behind the control gate, like a terminal screen, so every rule is
/// `GuildhallAPI.control`'s: the password is attached there and the first refusal is
/// latched there. Windows only for now; another computer answers 503 with the reason,
/// which `control` raises as `cmuxUnavailable(reason)` and `reason(_:)` turns back into
/// words.
struct DesktopAPI: Sendable {
	let api: GuildhallAPI

	init(_ api: GuildhallAPI) { self.api = api }

	struct Screen: Decodable, Sendable, Equatable, Identifiable {
		let i: Int
		let w: Int
		let h: Int
		let primary: Bool
		var id: Int { i }
	}

	/// The computer's screens, in Windows' order (the main one is not always first).
	func screens() async throws -> [Screen] {
		let reply = try await api.control("/api/desktop/screens")
		guard reply.status == 200 else { throw APIError.server(status: reply.status, message: reply.errorText) }
		struct Body: Decodable { let screens: [Screen] }
		guard let body = try? JSONDecoder().decode(Body.self, from: reply.data) else { throw APIError.badResponse("an unreadable list of screens") }
		return body.screens
	}

	enum Frame: Sendable, Equatable {
		/// `304`: the screen has not changed since `etag`.
		case unchanged
		case changed(Data, etag: String?)
	}

	/// A picture of `screen` (-1 for every screen side by side), `width` pixels wide.
	/// Pass the last `etag` to get `.unchanged` for a still screen: the server then sends
	/// no picture at all.
	func frame(screen: Int, width: Int, etag: String?) async throws -> Frame {
		let query = [URLQueryItem(name: "screen", value: String(screen)), URLQueryItem(name: "w", value: String(width))]
		let reply = try await api.control("/api/desktop/frame", query: query, timeout: 15, headers: etag.map { ["If-None-Match": $0] } ?? [:])
		switch reply.status {
		case 304: return .unchanged
		case 200: return .changed(reply.data, etag: reply.header("etag"))
		default: throw APIError.server(status: reply.status, message: reply.errorText)
		}
	}

	struct Process: Decodable, Sendable, Equatable, Identifiable {
		let pid: Int
		let name: String
		let title: String?
		let mb: Int
		/// Share of the whole machine since the last list; nil on the first list.
		let cpu: Double?
		/// Why the server will not end this one, or nil when it may be ended.
		let locked: String?
		var id: Int { pid }
	}

	func processes() async throws -> [Process] {
		let reply = try await api.control("/api/desktop/procs")
		guard reply.status == 200 else { throw APIError.server(status: reply.status, message: reply.errorText) }
		struct Body: Decodable { let procs: [Process] }
		guard let body = try? JSONDecoder().decode(Body.self, from: reply.data) else { throw APIError.badResponse("an unreadable process list") }
		return body.procs
	}

	/// Ends `pid`, only if it is still `name` (the server checks, since a pid can be
	/// reused between the list and the press). **Never retried**: the person presses again.
	func end(pid: Int, name: String) async throws {
		struct Body: Encodable { let pid: Int, name: String }
		let reply = try await api.control("/api/desktop/kill", method: "POST", json: try JSONEncoder().encode(Body(pid: pid, name: name)), timeout: 20)
		guard reply.status == 200 else { throw APIError.server(status: reply.status, message: reply.errorText) }
	}

	/// What to show for a failure, in the server's words where it gave some.
	static func reason(_ error: Error) -> String {
		switch error {
		case APIError.cmuxUnavailable(let why): why == "locked" ? "The screen is locked, or an admin prompt is up." : why
		case APIError.server(_, let message?): message
		case let e as APIError: e.message
		default: error.localizedDescription
		}
	}

	/// Whether the failure is a refused or missing password, which only a person can fix:
	/// polling on would spend the five free tries (API.md §0.3).
	static func needsPerson(_ error: Error) -> Bool {
		switch error {
		case APIError.control, APIError.wrongPasscode, APIError.passcodeLocked, APIError.signedOut, APIError.notConfigured: true
		default: false
		}
	}
}
