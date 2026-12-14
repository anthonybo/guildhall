import Foundation

/// What the terminal screen needs from the network, and nothing more.
///
/// A protocol so this folder never depends on how requests are built or authorized:
/// the app implements it over its API client, tests and previews over
/// `FakeTerminalBackend`. Every method throws a `TerminalError` for anything the
/// server refused, so the screen can tell the cases apart (`TerminalError.fromHTTP`
/// does the mapping from a reply, in one place).
protocol TerminalBackend: Sendable {
	/// `GET /api/screen?id=…[&pane=…]`, conditional on `ifNoneMatch` (ios/API.md §3).
	/// A `304` comes back as a `ScreenRead` with no body. `pane` reads another pane of the
	/// session's tab, a backlog beside the chat; nil is the session's own.
	func screen(sessionID: String, pane: String?, ifNoneMatch: String?) async throws -> ScreenRead

	/// `POST /api/click`: a tap at a cell of another pane of the tab (API.md §6). Refused
	/// for the session's own pane, which is driven by typing and keys.
	func click(sessionID: String, pane: String, row: Int, col: Int) async throws

	/// `POST /api/key` with one of the keys the server accepts (API.md §4).
	func key(sessionID: String, key: TerminalKey) async throws

	/// `POST /api/send` (API.md §5). Returns the server's `note`, if it sent one —
	/// e.g. "queued — …" when the message waits behind a background job, which the
	/// screen must show.
	func send(sessionID: String, text: String, idempotencyKey: String) async throws -> String?

	/// `POST /api/upload` with an image already made acceptable (`ImagePrep`). Returns
	/// the path on the Mac, to put in a message.
	func upload(image: Data) async throws -> String

	/// `GET /api/image?id=…&name=…`: a picture the screen is drawing, by the file name
	/// printed above it. The screen read carries only its placeholder cells; the server
	/// finds the picture through the session's transcript (`src/data/shown.ts`), as it
	/// does for the browser (`web/termimages.ts`).
	func picture(sessionID: String, name: String) async throws -> Data

	/// `GET /api/commands?id=…`: the slash commands for the menu.
	func commands(sessionID: String) async throws -> [SlashCommand]

	/// `POST /api/look`: a different character for the session, picked by the server.
	/// Returns the new look so the title can wear it before the feed brings it. Sent once
	/// per press and never retried: each request is a new random look.
	func newLook(sessionID: String) async throws -> (palette: Int, hueShift: Int)

	/// Lets requests through again after a refusal stopped them. Called only for the
	/// person's own "Try again" (`TerminalModel.resume()`), never from a timer: the
	/// refusal is latched below this, shared with the history and the feed, and without
	/// clearing it every retry failed at once without reaching the server — the button
	/// did nothing. From a timer it would resend a refused password every tick.
	func clearRefusal() async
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

	/// The button's words. The browser's faces (`web/termform.ts:196-239`) were key
	/// chords with an abbreviation ("⌃⏎ now", "⌃B bg"); on a phone, which has no ctrl
	/// or shift key, they read as a puzzle, so the shortcuts say what they DO. The
	/// four plain keys have a symbol as well, and show only that.
	var label: String {
		switch self {
		case .up: "Up"
		case .down: "Down"
		case .enter: "Return"
		case .escape: "Esc"
		case .ctrlEnter: "Send Now"
		case .shiftTab: "Mode"
		case .ctrlB: "Background"
		case .ctrlO: "Transcript"
		}
	}

	/// The SF Symbol for a key that has one: the arrows and Return. nil draws the
	/// label. Not `escape` for Esc: on the key bar its circled arrow read as History or
	/// Undo (seen in the tour screenshot), and "Esc" is printed on every keyboard.
	var symbol: String? {
		switch self {
		case .up: "chevron.up"
		case .down: "chevron.down"
		case .enter: "return"
		default: nil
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
