import SwiftUI

/// The terminal screen driven by the real server: `TerminalBackend` over `ControlAPI`.
///
/// The terminal knows nothing about auth, the control latch or HTTP; the networking layer
/// knows nothing about screens. This is the one place they meet, so the mapping of a
/// refusal to what the terminal does about it (stop polling, or keep going) lives here.
struct ControlBackend: TerminalBackend {
	let control: ControlAPI

	func screen(sessionID: String, pane: String?, ifNoneMatch: String?) async throws -> ScreenRead {
		do {
			switch try await control.screen(sessionID: try id(sessionID), pane: pane, etag: ifNoneMatch) {
			case .unchanged: return ScreenRead(body: nil, etag: ifNoneMatch)
			case .changed(let data, let etag): return ScreenRead(body: data, etag: etag)
			}
		} catch { throw Self.terminalError(error) }
	}

	func click(sessionID: String, pane: String, row: Int, col: Int) async throws {
		do { try await control.click(sessionID: try id(sessionID), pane: pane, row: row, col: col) } catch { throw Self.terminalError(error) }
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

	func picture(sessionID: String, name: String) async throws -> Data {
		// `[Image #N]` is a picture sent with a message (TerminalLines.pastedTags), found by
		// its number; `#RRGGBB` is the id of a thumbnail Claude Code drew without a name; anything
		// else is a file name printed above a picture Claude read.
		let pasted = name.wholeMatch(of: /\[Image #([0-9]+)\]/).map { String($0.output.1) }
		let thumb = name.hasPrefix("#") ? URLQueryItem(name: "thumb", value: String(name.dropFirst())) : nil
		let which = thumb ?? pasted.map { URLQueryItem(name: "pasted", value: $0) } ?? URLQueryItem(name: "name", value: name)
		let query = [URLQueryItem(name: "id", value: try id(sessionID).rawValue), which]
		let reply = try await control.api.control("/api/image", query: query, timeout: TranscriptAPI.pageTimeout)
		guard reply.status == 200 else { throw Self.terminalError(APIError.server(status: reply.status, message: reply.errorText)) }
		return reply.data
	}

	func commands(sessionID: String) async throws -> [SlashCommand] {
		do {
			return try await ComposerAPI(control.api).commands(sessionID: try id(sessionID))
				.map { SlashCommand(name: $0.name, description: $0.description, scope: $0.scope) }
		} catch { throw Self.terminalError(error) }
	}

	func newLook(sessionID: String) async throws -> (palette: Int, hueShift: Int) {
		do { return try await control.newLook(sessionID: try id(sessionID)) } catch { throw Self.terminalError(error) }
	}

	func clearRefusal() async { await control.api.retry() }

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
		if let api = store.api {
			// This body runs on every feed push (~2 s), because the title reads the list.
			// `.equatable()` keeps that here: the terminal below is rebuilt only when the
			// title, the session or the connection changes, not to allocate a model that
			// @State throws away.
			SessionTerminal(id: id, title: session?.displayName ?? "Session", look: session.map(CharacterLook.init),
			                panes: (session?.panes ?? []).map { TerminalPane(surface: $0.surface, title: $0.title ?? "", dir: $0.dir) },
			                ownPane: session?.surface, api: api)
				.equatable()
				// A fresh model per session AND per connection. Per session: SwiftUI reuses
				// the view when a deep link replaces one session with another, and the old
				// poll would carry on. Per connection: a deep link followed while Settings
				// was open can draw this before the store swaps in the new server, and the
				// model would keep the old address, password and refusal latch for its life.
				.id(Identity(session: id, api: ObjectIdentifier(api)))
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

	private struct Identity: Hashable {
		let session: SessionID
		let api: ObjectIdentifier
	}
}

/// The terminal and its History button, for one session over one connection.
struct SessionTerminal: View, Equatable {
	let id: SessionID
	let title: String
	/// Changes with the session's state, so the worker in the title types while it works.
	/// Only the title redraws for it: the terminal's model is kept by `.id` above.
	let look: CharacterLook?
	/// The tab's panes, for the chips over the screen; they change when a backlog opens.
	let panes: [TerminalPane]
	let ownPane: String?
	let api: GuildhallAPI

	nonisolated static func == (a: SessionTerminal, b: SessionTerminal) -> Bool {
		a.id == b.id && a.title == b.title && a.look == b.look && a.panes == b.panes && a.ownPane == b.ownPane && a.api === b.api
	}

	private var backend: any TerminalBackend {
		#if DEBUG
		if UITesting.fakeTerminal { return FakeTerminalBackend(sendDelay: .milliseconds(700)) }
		#endif
		return ControlBackend(control: ControlAPI(api))
	}

	var body: some View {
		TerminalScreen(sessionID: id.rawValue, title: title, look: look, panes: panes, ownPane: ownPane, backend: backend)
			.toolbar {
				// The computer's desktop and programs, beside its session: watch a test run,
				// end the game it hung. The browser's terminal bar has the same two.
				// A button each: behind one menu, the processes sat under the video's icon.
				ToolbarItem(placement: .topBarTrailing) { DesktopButton() }
				ToolbarItem(placement: .topBarTrailing) { ProcessesButton() }
				ToolbarItem(placement: .topBarTrailing) {
					// The destination is built with the toolbar, before anyone taps; the
					// wrapper defers the history's models until it is pushed.
					NavigationLink {
						LazyHistory(id: id, title: title, look: look, api: api)
					} label: {
						Label("History", systemImage: "text.bubble")
					}
					.accessibilityIdentifier("history")
				}
			}
	}
}

/// Makes `HistoryView` — and its model, image cache and their allocations — only when
/// its body is asked for, which is when it is shown.
private struct LazyHistory: View {
	let id: SessionID
	let title: String
	let look: CharacterLook?
	let api: GuildhallAPI

	var body: some View {
		HistoryView(sessionID: id.rawValue, api: TranscriptAPI(api), title: title, look: look)
			// Now, while the session's screen is still there to let go of it: on return iOS
			// brought the keyboard back, and if the phone had been turned meanwhile it
			// announced the wrong height (318 for 345) and the box ended up behind it (B-43).
			.onAppear { KeyboardSpace.letGo() }
	}
}

/// A session screen's title: the session's worker, as on its home row, beside its name —
/// so tapping a worker lands on a screen with that worker in it — and an optional
/// caption line naming which view of the session this is.
struct SessionTitle: View {
	let title: String
	var caption: String?
	let look: CharacterLook?
	let id: String
	/// Off while the screen is not on top, so a worker nobody sees does not tick.
	var active = true
	/// In a phone's bar beside buttons: the name on two small lines rather than one.
	var compact = false

	var body: some View {
		HStack(spacing: compact ? 6 : 8) {
			if let look {
				// Head and shoulders at the compact row's scale: 32 pt, inside the bar's 44.
				// Capped, because it grows with Dynamic Type and the bar does not.
				CharacterView(look: look, id: id, scale: 2, rows: 16, active: active)
					.opacity(look.receded ? 0.7 : 1)
					.dynamicTypeSize(...DynamicTypeSize.large)
			}
			// Cut in the middle: session names share their starts ("guildhall-…") and differ
			// at the end, which is the part the default tail truncation cut.
			if compact {
				Text(title)
					.font(.footnote.weight(.semibold))
					.lineLimit(2)
					.truncationMode(.middle)
					.minimumScaleFactor(0.8)
					.multilineTextAlignment(.leading)
					.dynamicTypeSize(...DynamicTypeSize.large)
			} else {
				VStack(alignment: look == nil ? .center : .leading, spacing: 0) {
					Text(title)
						.font(.headline)
						.lineLimit(1)
						.truncationMode(.middle)
					if let caption {
						Text(caption)
							.font(.caption)
							.foregroundStyle(.secondary)
							.lineLimit(1)
					}
				}
			}
		}
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(.isHeader)
	}
}

/// A terminal's title, which is also its menu: the name with a small arrow, as the
/// desktop view's screen picker has. The menu was a fourth button, and with four iOS 26
/// had about 75 pt left on a 402 pt phone and drew no name at all.
struct SessionTitleMenu<Items: View>: View {
	let title: String
	let look: CharacterLook?
	let id: String
	let active: Bool
	/// The bar's width.
	let bar: CGFloat
	@ViewBuilder let items: Items

	/// What the back button, three buttons and their gaps leave. Set exactly, because a
	/// title wider than its room is left out by iOS, not shortened.
	nonisolated static func room(bar: CGFloat) -> CGFloat { min(max(bar - 276, 80), 320) }

	var body: some View {
		let room = Self.room(bar: bar)
		Menu {
			items
		} label: {
			HStack(spacing: 4) {
				SessionTitle(title: title, look: look, id: id, active: active, compact: room < 240)
				Image(systemName: "chevron.down")
					.font(.caption2.weight(.semibold))
					.foregroundStyle(.secondary)
			}
			.frame(width: room)
			.contentShape(Rectangle())
		}
		.tint(.primary)
		.accessibilityLabel(title)
		.accessibilityHint("Select text, copy the screen, change the character.")
		.accessibilityIdentifier("terminal-more")
	}
}
