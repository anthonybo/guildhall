import Foundation

/// What the terminal screen needs from the network, and nothing more.
///
/// A protocol so this folder never depends on how requests are built or authorized:
/// the app implements it over its API client, tests and previews over
/// `FakeTerminalBackend`. Every method throws a `TerminalError` for anything the
/// server refused, so the screen can tell the cases apart (`TerminalError.fromHTTP`
/// does the mapping from a reply, in one place).
protocol TerminalBackend: Sendable {
	/// `GET /api/screen?id=…`, conditional on `ifNoneMatch` (ios/API.md §3).
	/// A `304` comes back as a `ScreenRead` with no body.
	func screen(sessionID: String, ifNoneMatch: String?) async throws -> ScreenRead

	/// `POST /api/key` with one of the keys the server accepts (API.md §4).
	func key(sessionID: String, key: TerminalKey) async throws

	/// `POST /api/send` (API.md §5). Returns the server's `note`, if it sent one —
	/// e.g. "queued — …" when the message waits behind a background job, which the
	/// screen must show.
	func send(sessionID: String, text: String, idempotencyKey: String) async throws -> String?

	/// `POST /api/upload` with an image already made acceptable (`ImagePrep`). Returns
	/// the path on the Mac, to put in a message.
	func upload(image: Data) async throws -> String

	/// `GET /api/commands?id=…`: the slash commands for the menu.
	func commands(sessionID: String) async throws -> [SlashCommand]
}

/// One `/api/screen` reply.
struct ScreenRead: Sendable, Equatable {
	/// The raw body, or nil for `304 Not Modified`: the screen has not changed since
	/// the tag that was sent, and there is nothing to decode or draw.
	var body: Data?
	/// The reply's `ETag`, to send back next time.
	var etag: String?
}

/// The keys `/api/key` accepts — the complete list from `src/control.ts:348-384`.
/// Anything else is a 400, so there is deliberately no way to name another key.
enum TerminalKey: String, CaseIterable, Sendable {
	case up
	case down
	case enter
	case escape
	case ctrlEnter = "ctrl+enter"
	case shiftTab = "shift+tab"
	case ctrlB = "ctrl+b"
	case ctrlO = "ctrl+o"

	/// The button's face. The browser's labels (`web/termform.ts:196-239`): words as
	/// well as symbols for the shortcuts, because a phone has no ctrl or shift key and
	/// ⌃ and ⇧ alone are not something anybody reads at a glance.
	var label: String {
		switch self {
		case .up: "▲"
		case .down: "▼"
		case .enter: "⏎"
		case .escape: "esc"
		case .ctrlEnter: "⌃⏎ now"
		case .shiftTab: "⇧⇥ mode"
		case .ctrlB: "⌃B bg"
		case .ctrlO: "⌃O log"
		}
	}

	/// What VoiceOver says, and what a long press explains.
	var meaning: String {
		switch self {
		case .up: "Move up the list"
		case .down: "Move down the list"
		case .enter: "Choose the highlighted option, or send what is typed"
		case .escape: "Cancel the prompt"
		case .ctrlEnter: "Send now, interrupting the turn in progress"
		case .shiftTab: "Cycle the permission mode"
		case .ctrlB: "Move a running shell command to the background"
		case .ctrlO: "Open or close the detailed transcript"
		}
	}
}

/// Why a terminal request did not work, in the groups the screen treats differently.
enum TerminalError: Error, Equatable, Sendable {
	/// 401 or 429: a secret was refused, or too many were. **Polling stops.** Every
	/// request carrying a wrong control password burns a try, and the browser once
	/// locked a phone out for 30 minutes at a time by polling every 2 s with a stale
	/// one (API.md §0.3, `web/termpass.ts:9-24`). Only the person starts it again.
	case unauthorized(String)
	/// 403: control is off on the Mac, or this device is not on loopback or the
	/// tailnet. A setting, not a credential — but API.md says stop on any 403 too.
	case controlOff(String)
	/// 404: the session has ended, or is not in a cmux tab.
	case sessionGone(String)
	/// 400: the server read the request and said no, with a reason worth showing
	/// ("send one line at a time", "too long — …", "the message did not arrive — …").
	case refused(String)
	/// Network failure, a timeout, 5xx: try again. For a send, NOT evidence that the
	/// message failed (API.md §5).
	case transient(String)

	/// The words to show.
	var message: String {
		switch self {
		case .unauthorized(let m), .controlOff(let m), .sessionGone(let m), .refused(let m), .transient(let m): m
		}
	}

	/// Whether this ends all polling until the person acts (API.md "Must not miss").
	var stopsPolling: Bool {
		switch self {
		case .unauthorized, .controlOff: true
		case .sessionGone, .refused, .transient: false
		}
	}

	/// The error for a non-2xx reply, so every implementation of `TerminalBackend`
	/// branches the same way (API.md §0.2-0.3).
	///
	/// A 401 is either secret: HTML means the view session is gone (passcode), JSON
	/// means the control password was wrong. Both stop polling.
	static func fromHTTP(status: Int, body: Data, contentType: String?) -> TerminalError {
		let html = contentType?.lowercased().contains("text/html") ?? false
		let said = (try? JSONDecoder().decode(ErrorBody.self, from: body))?.error
		switch status {
		case 401:
			return .unauthorized(html ? "The passcode is no longer accepted. Enter it again in Settings." : "The control password was not accepted.")
		case 429:
			return .unauthorized(said.map { "Too many wrong tries: \($0)." } ?? "Too many wrong tries. Wait a moment.")
		case 403:
			return .controlOff(said == "control is off" ? "Control is off on the Mac." : (said ?? "Control is not allowed from this device."))
		case 404:
			return .sessionGone(said ?? "That session is gone.")
		case 400:
			return .refused(said ?? "The server refused that.")
		default:
			return .transient(said ?? "The server answered \(status).")
		}
	}

	private struct ErrorBody: Decodable {
		let error: String
	}
}
