import Foundation

/// The control routes the terminal screen needs, against API.md §3-§6.
///
/// A thin layer over `GuildhallAPI.control`, which owns the rules every one of these
/// shares: the session id and control password are attached there, and the first
/// 401/403/429 from the control gate is latched there, so after one refusal every
/// method here fails at once without sending (API.md §0.3). A caller polling the
/// screen should stop its timer on `APIError.control`, and resume only after the
/// person changes the password in Settings (which builds a new `GuildhallAPI`) or
/// presses Try again, which must call `GuildhallAPI.retry()` to clear the latch.
struct ControlAPI: Sendable {
	let api: GuildhallAPI

	init(_ api: GuildhallAPI) { self.api = api }

	// MARK: §3 GET /api/screen

	enum Screen: Sendable, Equatable {
		/// `304`: nothing drawn has changed since `etag`.
		case unchanged
		/// The raw reply: cmux's `terminal.replay` JSON with `render_grid` inside
		/// (API.md §3 "Grid format"). Decoding it is the terminal screen's business.
		case changed(Data, etag: String?)
	}

	/// What the terminal shows right now. Pass the last `etag` back to get
	/// `.unchanged` instead of the whole grid; forget it when switching session or
	/// pane, and after an error (API.md §3 "Caching"). Deadline 20 s (§3 "Polling").
	///
	/// Do not call this while another read or a send is in flight (§3 "Polling").
	func screen(sessionID: SessionID, pane: String? = nil, etag: String? = nil) async throws -> Screen {
		var query = [URLQueryItem(name: "id", value: sessionID.rawValue)]
		if let pane { query.append(URLQueryItem(name: "pane", value: pane)) }
		let reply = try await api.control(
			"/api/screen", query: query, timeout: 20, headers: etag.map { ["If-None-Match": $0] } ?? [:])
		switch reply.status {
		case 304: return .unchanged
		case 200: return .changed(reply.data, etag: reply.header("etag"))
		default: throw Self.failure(reply)
		}
	}

	// MARK: §4 POST /api/key

	/// The complete set the server accepts (API.md §4, `src/control.ts:348-384`).
	/// Anything else is a 400, so it is not representable here.
	enum Key: String, CaseIterable, Sendable {
		case up, down, enter, escape
		case ctrlEnter = "ctrl+enter"
		case shiftTab = "shift+tab"
		case ctrlB = "ctrl+b"
		case ctrlO = "ctrl+o"
	}

	/// Presses `key` in the session's own pane.
	func key(sessionID: SessionID, key: Key) async throws {
		let body = try JSONEncoder().encode(["id": sessionID.rawValue, "key": key.rawValue])
		let reply = try await api.control("/api/key", method: "POST", json: body)
		guard reply.status == 200 else { throw Self.failure(reply) }
	}

	// MARK: §5 POST /api/send

	/// The longest a send can take: a Codex pane waits ~18.5 s between Enters and a
	/// long paste measured 21.4 s (API.md §5), so the browser's 35 s.
	static let sendTimeout: TimeInterval = 35
	/// `src/ask.ts:28,58`.
	static let maxSendLength = 20_000

	/// A fresh idempotency key: 16 random bytes as hex, as the browser makes them
	/// (API.md §5, `web/termstate.ts:211-223`). Make ONE per composed message and pass
	/// the same one to every retry of it; a new key on a retry can send it twice.
	static func newSendKey() -> String {
		var generator = SystemRandomNumberGenerator()
		return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
	}

	/// Types one line into the session and submits it. Returns the server's `note`
	/// when it has one ("queued — …", "already sending that message"), to show.
	///
	/// `APIError.timedOut` or `.unreachable` does NOT mean it failed: retry with the
	/// same `key` (API.md §5). Refused here, before sending, are the cases the server
	/// would refuse anyway: empty, more than one line, or too long.
	func send(sessionID: SessionID, text: String, key: String) async throws -> String? {
		let trimmed = text.trimmingCharacters(in: .whitespaces)
		guard !trimmed.isEmpty else { throw APIError.badResponse("nothing to send") }
		guard !trimmed.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) else {
			throw APIError.server(status: 400, message: "send one line at a time")
		}
		guard trimmed.count <= Self.maxSendLength else {
			throw APIError.server(status: 400, message: "too long to send in one message")
		}
		guard (8...128).contains(key.count) else { throw APIError.badResponse("the send key must be 8 to 128 characters") }
		let body = try JSONEncoder().encode(["id": sessionID.rawValue, "text": text, "key": key])
		let reply = try await api.control("/api/send", method: "POST", json: body, timeout: Self.sendTimeout)
		guard reply.status == 200 || reply.status == 202 else { throw Self.failure(reply) }
		struct OK: Decodable { let note: String? }
		return (try? JSONDecoder().decode(OK.self, from: reply.data))?.note
	}

	// MARK: §6 POST /api/click

	/// A left click at a 0-based cell of ANOTHER pane in the session's tab (one of
	/// `Session.panes[].surface` other than `Session.surface`); the session's own pane
	/// is refused with 404. The browser repaints 250 ms later.
	func click(sessionID: SessionID, pane: String, row: Int, col: Int) async throws {
		guard (0...999).contains(row), (0...999).contains(col) else {
			throw APIError.server(status: 400, message: "not a cell")
		}
		struct Body: Encodable { let id: String, pane: String, row: Int, col: Int }
		let body = try JSONEncoder().encode(Body(id: sessionID.rawValue, pane: pane, row: row, col: col))
		let reply = try await api.control("/api/click", method: "POST", json: body)
		guard reply.status == 200 else { throw Self.failure(reply) }
	}

	private static func failure(_ reply: APIResponse) -> APIError {
		.server(status: reply.status, message: reply.errorText)
	}
}
