import SwiftUI

/// The terminal screen driven by the real server: `TerminalBackend` over `ControlAPI`.
///
/// The terminal knows nothing about auth, the control latch or HTTP; the networking layer
/// knows nothing about screens. This is the one place they meet, so the mapping of a
/// refusal to what the terminal does about it (stop polling, or keep going) lives here.
struct ControlBackend: TerminalBackend {
	let control: ControlAPI

	func screen(sessionID: String, ifNoneMatch: String?) async throws -> ScreenRead {
		do {
			switch try await control.screen(sessionID: try id(sessionID), etag: ifNoneMatch) {
			case .unchanged: return ScreenRead(body: nil, etag: ifNoneMatch)
			case .changed(let data, let etag): return ScreenRead(body: data, etag: etag)
			}
		} catch { throw Self.terminalError(error) }
	}

	func key(sessionID: String, key: TerminalKey) async throws {
		// The two enums list the same keys the server accepts; one that ever is not in
		// both is refused here rather than sent as something else.
		guard let k = ControlAPI.Key(rawValue: key.rawValue) else { throw TerminalError.refused("That key cannot be sent.") }
		do { try await control.key(sessionID: try id(sessionID), key: k) } catch { throw Self.terminalError(error) }
	}

	func send(sessionID: String, text: String, idempotencyKey: String) async throws -> String? {
		do { return try await control.send(sessionID: try id(sessionID), text: text, key: idempotencyKey) } catch { throw Self.terminalError(error) }
	}

	func upload(image: Data) async throws -> String {
		do {
			return try await ComposerAPI(control.api).upload(image)
		} catch APIError.server(413, let message) {
			// Too large is the picture's fault, not the network's: not worth retrying.
			throw TerminalError.refused(message ?? "That picture is too large to send.")
		} catch { throw Self.terminalError(error) }
	}

	func commands(sessionID: String) async throws -> [SlashCommand] {
		do {
			return try await ComposerAPI(control.api).commands(sessionID: try id(sessionID))
				.map { SlashCommand(name: $0.name, description: $0.description, scope: $0.scope) }
		} catch { throw Self.terminalError(error) }
	}

	private func id(_ raw: String) throws -> SessionID {
		guard let id = SessionID(raw) else { throw TerminalError.sessionGone("Not a session id.") }
		return id
	}

	/// What the terminal should do about each failure. Anything that would repeat a refused
	/// password stops the poll — the server locks a device out after five wrong tries, and
	/// a screen that polls every 2 s spends them in ten seconds (API.md §0.3).
	static func terminalError(_ error: Error) -> TerminalError {
		if let t = error as? TerminalError { return t }
		guard let e = error as? APIError else { return .transient(error.localizedDescription) }
		switch e {
		case .control(let refusal):
			switch refusal {
			case .off, .notOnTailnet: return .controlOff(refusal.message)
			case .wrongPassword, .locked: return .unauthorized(refusal.message)
			case .refused(let words): return .refused(words)
			}
		case .wrongPasscode, .passcodeLocked, .signedOut, .notConfigured, .blockedByTransportSecurity:
			return .unauthorized(e.message)
		case .server(404, let message): return .sessionGone(message ?? "That session is gone.")
		case .server(400, let message): return .refused(message ?? "The server refused that.")
		default: return .transient(e.message)
		}
	}
}

/// Where a session row and `guildhall://session/<id>` land: its live terminal.
struct SessionScreen: View {
	let id: SessionID
	@Environment(SessionStore.self) private var store

	/// Case-insensitive: cmux's ids arrive upper-case in some fields (API.md §1).
	private var session: Session? {
		store.sessions.first { $0.id.caseInsensitiveCompare(id.rawValue) == .orderedSame }
	}

	var body: some View {
		if let control = store.control {
			TerminalScreen(sessionID: id.rawValue, title: session?.name ?? session?.proj ?? "Session", backend: ControlBackend(control: control))
				// A fresh model per session: SwiftUI reuses the view when a deep link
				// replaces one session with another, and the old poll would carry on.
				.id(id)
				.toolbar {
					ToolbarItem(placement: .topBarTrailing) {
						NavigationLink {
							HistoryView(sessionID: id.rawValue, control: control)
								.id(id)
						} label: {
							Label("History", systemImage: "text.bubble")
						}
						.accessibilityIdentifier("history")
					}
				}
		} else {
			ContentUnavailableView {
				Label("Not connected", systemImage: "wifi.slash")
			} description: {
				Text("Add the Mac's address and passcode in Settings.")
			} actions: {
				// Which session the link asked for, so it can be told apart from a wrong one.
				Text(id.rawValue)
					.font(.footnote.monospaced())
					.textSelection(.enabled)
					.accessibilityIdentifier("session-id")
			}
		}
	}
}
