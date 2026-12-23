#if DEBUG
import Foundation

/// A terminal without a server: serves a fixture screen and records every key and
/// send, so the screen can be driven in previews and tests with nothing on the
/// network and nothing typed into a real session.
///
/// Answers like the server does where it matters: an `If-None-Match` equal to the
/// current tag gets a 304 (no body), and failures are thrown as `TerminalError`.
actor FakeTerminalBackend: TerminalBackend {
	static let sessionID = "00000000-0000-4000-8000-000000000001"

	struct Sent: Equatable, Sendable {
		var text: String
		var key: String
	}

	private(set) var screenCalls = 0
	private(set) var tagsSent: [String?] = []
	private(set) var keys: [TerminalKey] = []
	private(set) var sends: [Sent] = []

	private var body: Data
	private var version = 1
	private var screenError: TerminalError?
	/// Thrown by the next sends, in order; after that, sends succeed.
	private var sendErrors: [TerminalError]
	private var sendNote: String?

	init(screen: Data = FakeTerminalBackend.fixture, screenError: TerminalError? = nil, sendErrors: [TerminalError] = [], sendNote: String? = nil, sendDelay: Duration? = nil) {
		self.body = screen
		self.screenError = screenError
		self.sendErrors = sendErrors
		self.sendNote = sendNote
		self.sendDelay = sendDelay
	}

	func screen(sessionID: String, pane: String?, ifNoneMatch: String?) async throws -> ScreenRead {
		screenCalls += 1
		tagsSent.append(ifNoneMatch)
		panesRead.append(pane)
		if let pane, let other = paneScreens[pane] {
			let tag = "\"pane-\(pane)\""
			return ScreenRead(body: ifNoneMatch == tag ? nil : other, etag: tag)
		}
		if let screenDelay { try await Task.sleep(for: screenDelay) }
		if let screenError { throw screenError }
		let tag = "\"fixture-\(version)\""
		if ifNoneMatch == tag { return ScreenRead(body: nil, etag: tag) }
		return ScreenRead(body: body, etag: tag)
	}

	/// Recorded when it LANDS, after `keyDelays`: the order the server would see. A key
	/// with an error in `keyErrors` is refused after its delay and not recorded.
	func key(sessionID: String, key: TerminalKey) async throws {
		keyCalls += 1
		if let delay = keyDelays[key] { try await Task.sleep(for: delay) }
		if let error = keyErrors[key] { throw error }
		keys.append(key)
		landed.append("key:\(key.rawValue)")
	}

	/// Which pane each read asked for, nil for the session's own.
	private(set) var panesRead: [String?] = []
	/// Other panes of the tab and what they show.
	private var paneScreens: [String: Data] = [:]
	func setPaneScreen(_ body: Data, for pane: String) { paneScreens[pane] = body }
	/// Every tap in another pane, as the server would see it.
	private(set) var clicks: [(pane: String, row: Int, col: Int)] = []
	func click(sessionID: String, pane: String, row: Int, col: Int) async throws {
		clicks.append((pane, row, col))
	}

	/// Every key POST that reached the server, refused or not.
	private(set) var keyCalls = 0
	/// Keys and sends in the order they landed, for ordering between the two.
	private(set) var landed: [String] = []

	/// How long each key takes to land, so a slow first press can be overtaken.
	private var keyDelays: [TerminalKey: Duration] = [:]
	func setKeyDelay(_ delay: Duration?, for key: TerminalKey) { keyDelays[key] = delay }
	private var keyErrors: [TerminalKey: TerminalError] = [:]
	func setKeyError(_ error: TerminalError?, for key: TerminalKey) { keyErrors[key] = error }

	/// How many times the refusal latch was cleared, i.e. how many explicit retries.
	private(set) var refusalsCleared = 0
	func clearRefusal() async { refusalsCleared += 1 }

	/// How long a screen read takes, so a test can stop the poll mid-read.
	private var screenDelay: Duration?
	func setScreenDelay(_ delay: Duration?) { screenDelay = delay }

	func send(sessionID: String, text: String, idempotencyKey: String) async throws -> String? {
		sends.append(Sent(text: text, key: idempotencyKey))
		if let sendDelay { try await Task.sleep(for: sendDelay) }
		if !sendErrors.isEmpty { throw sendErrors.removeFirst() }
		landed.append("send")
		return sendNote
	}

	/// How long a send takes to land, so a key can be tapped while it is in the air.
	private var sendDelay: Duration?
	func setSendDelay(_ delay: Duration?) { sendDelay = delay }

	/// Every image uploaded, in order.
	private(set) var uploads: [Data] = []
	private(set) var commandCalls = 0
	/// Thrown by the next uploads, in order; after that, uploads succeed with a path
	/// numbered by how many have been uploaded.
	private var uploadErrors: [TerminalError] = []
	private var commandList: [SlashCommand] = FakeTerminalBackend.commandFixture
	private var commandsError: TerminalError?

	/// How long an upload takes; one canceled during it is counted.
	private var uploadDelay: Duration?
	private(set) var uploadsCanceled = 0
	func setUploadDelay(_ delay: Duration?) { uploadDelay = delay }

	func upload(image: Data) async throws -> String {
		uploads.append(image)
		if let uploadDelay {
			do { try await Task.sleep(for: uploadDelay) } catch {
				uploadsCanceled += 1
				throw error
			}
		}
		if !uploadErrors.isEmpty { throw uploadErrors.removeFirst() }
		return "/tmp/guildhall-uploads/fixture-\(uploads.count).jpg"
	}

	/// What `picture` answers, by file name; a name not here is not found.
	private var pictures: [String: Data] = [:]
	private(set) var pictureCalls: [String] = []

	func setPicture(_ name: String, _ data: Data) { pictures[name] = data }

	func picture(sessionID: String, name: String) async throws -> Data {
		pictureCalls.append(name)
		guard let data = pictures[name] else { throw TerminalError.sessionGone("no image by that name in this session") }
		return data
	}

	func commands(sessionID: String) async throws -> [SlashCommand] {
		commandCalls += 1
		if let commandsError { throw commandsError }
		return commandList
	}

	/// Every `newLook` request, counted whether it succeeded or not.
	private(set) var lookCalls = 0
	/// Thrown by the next `newLook`; after that, each call answers the next look in turn.
	private var lookError: TerminalError?
	func setLookError(_ error: TerminalError?) { lookError = error }

	func newLook(sessionID: String) async throws -> (palette: Int, hueShift: Int) {
		lookCalls += 1
		if let lookError { throw lookError }
		// Palette 0-5 like the six sprite sheets, hue steps of 55 like the server's.
		return (palette: lookCalls % 6, hueShift: 55 * (lookCalls / 6))
	}

	func setUploadErrors(_ errors: [TerminalError]) { uploadErrors = errors }
	func setCommands(_ list: [SlashCommand], error: TerminalError? = nil) {
		commandList = list
		commandsError = error
	}

	/// A few commands of each scope, in the server's order. Made-up names.
	static let commandFixture: [SlashCommand] = [
		SlashCommand(name: "clear", description: "Clear the conversation", scope: "built-in"),
		SlashCommand(name: "compact", description: "Summarize and continue", scope: "built-in"),
		SlashCommand(name: "example-review", description: "Review the current diff", scope: "project"),
		SlashCommand(name: "example-skill", description: "A skill with a long description that does not fit on one line of a phone", scope: "skill"),
		SlashCommand(name: "plugin:Example-Tool", description: "", scope: "plugin"),
	]

	/// Change what the screen shows; the next read gets the new body under a new tag.
	func setScreen(_ data: Data) {
		body = data
		version += 1
	}

	func setScreenError(_ error: TerminalError?) {
		screenError = error
	}

	/// A Claude Code screen, 64 columns: a reply with a colored marker, a picture
	/// (kitty placeholders, U+10EEEE as a JSON surrogate pair) under the file name it
	/// came from, a box, a list prompt whose selected row is inverse, the input box
	/// between two rules with an inverse cursor, and a status bar. No real names.
	static let fixture = Data(#"""
	{"render_grid":{"rows":18,"columns":64,
	"terminal_foreground":"#E6E6E6","terminal_background":"#1C1C1C",
	"styles":[{"id":0},
	{"id":1,"foreground":"#D77757","foreground_source":"rgb","bold":true},
	{"id":2,"foreground":"#999999","faint":true},
	{"id":3,"inverse":true},
	{"id":4,"foreground":"#4EBA65"},
	{"id":5,"foreground":"#B1B9F9","italic":true,"underline":true},
	{"id":6,"foreground":"#123456"}],
	"row_spans":[
	{"row":0,"column":0,"style_id":1,"text":"⏺"},
	{"row":0,"column":2,"style_id":0,"text":"Done. The tests pass and the build is green; the preview"},
	{"row":1,"column":2,"style_id":0,"text":"is ready to look at."},
	{"row":2,"column":2,"style_id":2,"text":"⎿  Read preview.png"},
	{"row":3,"column":4,"style_id":6,"text":"􎻮􎻮􎻮􎻮􎻮􎻮"},
	{"row":4,"column":4,"style_id":6,"text":"􎻮􎻮􎻮􎻮􎻮􎻮"},
	{"row":6,"column":0,"style_id":0,"text":"╭──────────────────────────╮"},
	{"row":7,"column":0,"style_id":0,"text":"│ Do you want to proceed?  │"},
	{"row":8,"column":0,"style_id":0,"text":"╰──────────────────────────╯"},
	{"row":9,"column":0,"style_id":3,"text":"❯ 1. Yes"},
	{"row":10,"column":2,"style_id":0,"text":"2. No, and tell Claude what to do differently"},
	{"row":11,"column":2,"style_id":5,"text":"see https://example.com/docs"},
	{"row":12,"column":0,"style_id":2,"text":"────────────────────────────────────────────────────────────────"},
	{"row":13,"column":0,"style_id":0,"text":"❯ "},
	{"row":13,"column":2,"style_id":3,"text":" "},
	{"row":14,"column":0,"style_id":2,"text":"────────────────────────────────────────────────────────────────"},
	{"row":15,"column":2,"style_id":4,"text":"⏵⏵ accept edits on"},
	{"row":15,"column":40,"style_id":2,"text":"ctx ▓▓▓▓░░░░ 42%"},
	{"row":17,"column":46,"style_id":2,"text":"✔ Update installed"}
	],
	"render_revision":7,"terminal_theme_revision":1204}}
	"""#.utf8)
}
#endif
