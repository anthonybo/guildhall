import SwiftUI

/// A session's live terminal: the screen, the answer keys, and a box that types into
/// it. The public entry to this folder.
///
/// Give it `.id(sessionID)` where it is shown if the same view can be reused for
/// another session; the model belongs to one session for its whole life.
struct TerminalScreen: View {
	let title: String
	/// The session's worker, drawn beside the title; nil where there is no session to
	/// draw (previews, tests), and then the title stands alone.
	var look: CharacterLook?
	/// Every pane in the session's tab and which is the session's own, when the tab is
	/// split (a backlog beside the chat); empty otherwise.
	var panes: [TerminalPane] = []
	var ownPane: String?
	private let sessionID: String
	@State private var model: TerminalModel
	@State private var cramped = false
	@State private var links: [URL] = []
	@State private var snapshot: ScreenSnapshot?
	/// On top of the navigation stack, between onAppear and onDisappear.
	@State private var visible = false
	/// This screen's width, which is its bar's: decides how the title fits (SessionTitle).
	@State private var barWidth: CGFloat = 390
	/// Wrapped is the default, as in the browser (`web/termstate.ts:29-42`): what you
	/// open this to do is read what the session said.
	@AppStorage("terminal.wrapped") private var wrapped = true
	/// The background the last screen read had, as CSS, or "" for none. Starts as the one
	/// cmux's default theme sends (#1e1e1e, read off the first screenshots).
	@AppStorage("terminal.lastBackground") private var lastBackground = "#1e1e1e"
	@Environment(\.scenePhase) private var scenePhase
	@Environment(\.colorScheme) private var colorScheme

	init(sessionID: String, title: String, look: CharacterLook? = nil, panes: [TerminalPane] = [], ownPane: String? = nil, backend: any TerminalBackend) {
		self.title = title
		self.look = look
		self.panes = panes
		self.ownPane = ownPane
		self.sessionID = sessionID
		_model = State(initialValue: TerminalModel(sessionID: sessionID, backend: backend))
	}

	/// The other panes are reachable only with the session's own known, as the server
	/// requires (it refuses a tap there); a tab of one pane has nothing to pick.
	private var split: Bool { panes.count > 1 && ownPane != nil }
	private var backlogPane: TerminalPane? { split ? PaneStrip.backlog(of: panes, own: ownPane) : nil }

	var body: some View {
		VStack(spacing: 0) {
			if split, let ownPane {
				PaneStrip(panes: panes, own: ownPane, model: model)
				Divider()
			}
			screen
				.frame(maxWidth: .infinity, maxHeight: .infinity)
			Divider()
			TerminalNote(model: model)
			TerminalKeyBar(model: model, backlog: BacklogKey.offered(commands: model.composer.commands, pane: backlogPane), backlogPane: backlogPane)
			TerminalComposer(model: model)
		}
		.modifier(KeyboardLift())
		.onGeometryChange(for: CGFloat.self, of: \.size.width) { barWidth = $0 }
		// Once per screen: the list says whether this project has /backlog, for its key.
		.task { await model.composer.loadCommands() }
		// The pane that was on screen closed (the backlog quit): back to the chat.
		.onChange(of: panes) { _, now in
			if let p = model.pane, !now.contains(where: { $0.surface == p }) { model.pane = nil }
		}
		// The keys, the box, the keyboard and any notice in the terminal's own scheme, on
		// its own background: in light mode they were white bands around a dark slab, which
		// read as two apps taped together (design review).
		.environment(\.colorScheme, chrome == nil ? colorScheme : .dark)
		.background {
			if let chrome { chrome.ignoresSafeArea() }
		}
		.onChange(of: model.grid?.background) { _, now in
			if model.grid != nil { lastBackground = now?.css ?? "" }
		}
		.navigationTitle(title)
		.navigationBarTitleDisplayMode(.inline)
		// The bar too, so the screen is one dark surface from the status bar down and
		// the empty rows above a short screen are the terminal, not a hole between bars.
		.toolbarBackground(chrome ?? .clear, for: .navigationBar)
		.toolbarBackground(chrome == nil ? .automatic : .visible, for: .navigationBar)
		.toolbarColorScheme(chrome == nil ? nil : .dark, for: .navigationBar)
		.toolbar {
			ToolbarItem(placement: .principal) {
				SessionTitleMenu(title: title, look: model.titleLook(look), id: sessionID, active: visible, bar: barWidth) { menuItems }
					.sensoryFeedback(.impact(weight: .light), trigger: model.looksChanged)
			}
		}
		.sheet(item: $snapshot) { TerminalTextSheet(text: $0.text) }
		.onAppear {
			visible = true
			model.start()
		}
		.onDisappear {
			visible = false
			model.stop()
		}
		// Not polling in the background: nobody is looking, and iOS would suspend the
		// requests anyway. Back in front it reads at once — but only if this is the
		// screen on top. A history pushed over it keeps it in the tree, and starting it
		// there ran a second control poll behind the history's.
		.onChange(of: scenePhase) { _, phase in
			if phase != .active {
				model.stop()
			} else if visible {
				model.start()
			}
		}
	}

	/// The terminal's background, when it is dark enough that the whole screen should be
	/// dark around it; nil for a light terminal or one that sends no colors, and then
	/// everything is the system's.
	///
	/// Before the first read it is the last background any session showed, because the bar
	/// has to be right from the push: when it turned dark only once the screen arrived,
	/// the back button's glass stayed light until something else redrew the bar (seen in
	/// the tour's first terminal screenshot). One cmux theme serves every session, so the
	/// last one is almost always the next one.
	private var chrome: Color? {
		let background = model.grid.map(\.background) ?? TerminalColor(css: lastBackground)
		guard let background, Self.isDark(background) else { return nil }
		return background.color
	}

	/// Darker than mid-gray by WCAG relative luminance: below 0.18 white text has more
	/// contrast than black (both about 4.6:1 at the crossover).
	nonisolated static func isDark(_ c: TerminalColor) -> Bool {
		func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
		return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue) < 0.18
	}

	/// One menu for what is done TO the screen, so the title keeps its room: copying
	/// it, and — only when the true grid is too small to read, so the choice changes
	/// something — whether it is reflowed — and a new character for the session.
	///
	/// The screen's items are disabled until there is a screen, not the whole menu: the
	/// server picks a character without cmux, so it works while the screen cannot be read.
	@ViewBuilder private var menuItems: some View {
		Button("Select Text", systemImage: "text.cursor", action: selectText)
			.disabled(model.grid == nil)
			.accessibilityIdentifier("terminal-select-text")
		Button("Copy Screen", systemImage: "doc.on.doc") {
			if let grid = model.grid { UIPasteboard.general.string = TerminalLines.plainText(grid) }
		}
		.disabled(model.grid == nil)
		.accessibilityIdentifier("terminal-copy-screen")
		// Also here, not only in the long press: this menu is the one that can be seen.
		LinkMenuItems(urls: model.grid == nil ? [] : links)
		// Here because this is the one menu a session's own screen has; the character is
		// the session's, not the terminal's. Dice rather than a person symbol: what it
		// does is roll a random one, and "person with an arrow" read as switching accounts.
		Button("New Character", systemImage: "dice") {
			Task { await model.changeLook(from: look) }
		}
		// Halted means a refused password: pressing would only be refused again.
		.disabled(model.changingLook || model.halted)
		.accessibilityIdentifier("terminal-new-character")
		if cramped {
			Picker(selection: $wrapped) {
				Label("Wrapped", systemImage: "text.alignleft").tag(true)
				Label("True Grid", systemImage: "squareshape.split.3x3").tag(false)
			} label: {
				Text("Layout")
			}
			.pickerStyle(.inline)
			.accessibilityIdentifier("terminal-mode")
		}
	}

	/// The screen as it is now, held still for the text sheet.
	private func selectText() {
		if let grid = model.grid { snapshot = ScreenSnapshot(text: TerminalLines.plainText(grid)) }
	}

	@ViewBuilder private var screen: some View {
		switch model.status {
		case .stopped(let error):
			stopped(error)
		default:
			if let grid = model.grid {
				// Another pane is a TUI, laid out by position: always the true grid, where a tap
				// maps to the cell under it and clicks there.
				TerminalGridView(grid: grid, preferWrapped: wrapped && model.pane == nil, cramped: $cramped, selectText: selectText, links: $links, pictures: model.pictures,
				                 tapCell: model.pane == nil ? nil : { row, col in Task { await model.click(row: row, col: col) } })
					// A fresh scroll view per pane: switching from the chat kept the chat's
					// position (its bottom) for the backlog.
					.id(model.pane ?? "chat")
					.overlay(alignment: .top) { trouble }
					// A tap on the screen puts the keyboard away. Simultaneous, so the
					// long-press menu and scrolling still get their own touches.
					.simultaneousGesture(TapGesture().onEnded { if model.composing { model.composing = false } })
			} else if case .trouble(let error) = model.status {
				ContentUnavailableView {
					Label(error.message, systemImage: icon(error))
				} description: {
					Text("Trying again.")
				}
			} else {
				ProgressView("Reading the screen…")
			}
		}
	}

	/// A failed read over a screen already shown: the screen stays (dimmed by
	/// nothing — it is the last true picture), with one line saying what is wrong.
	/// The browser replaces the screen with the error text instead; keeping it is
	/// kinder on a phone that drops in and out of signal.
	@ViewBuilder private var trouble: some View {
		if case .trouble(let error) = model.status {
			Label(error.message, systemImage: icon(error))
				.font(.footnote)
				.padding(.horizontal, 12)
				.padding(.vertical, 6)
				.background(.thinMaterial, in: Capsule())
				.padding(.top, 8)
				.accessibilityIdentifier("terminal-trouble")
		}
	}

	/// Polling has stopped and will not start by itself. A retry is offered, never
	/// automatic: with a wrong password every try counts toward a lockout.
	private func stopped(_ error: TerminalError) -> some View {
		ContentUnavailableView {
			Label(error.message, systemImage: icon(error))
		} description: {
			switch error {
			case .unauthorized:
				Text("Nothing more is sent until you try again, so a wrong password cannot lock this phone out. Check the control password in Settings first.")
			case .controlOff:
				Text("Turn control on in guildhall on the Mac, then try again.")
			default:
				EmptyView()
			}
		} actions: {
			Button { model.resume() } label: {
				// The background color on the gold, not the style's white: white on the
				// dark-mode gold is about 1.4:1.
				Text("Try again").foregroundStyle(Color(uiColor: .systemBackground))
			}
				.buttonStyle(.borderedProminent)
				.accessibilityIdentifier("terminal-resume")
		}
		.accessibilityIdentifier("terminal-stopped")
	}

	private func icon(_ error: TerminalError) -> String {
		switch error {
		case .unauthorized: "lock"
		case .controlOff: "hand.raised"
		case .sessionGone: "questionmark.square.dashed"
		case .refused: "exclamationmark.bubble"
		case .transient: "wifi.exclamationmark"
		}
	}
}

extension TerminalColor {
	/// `#rrggbb`, which `init(css:)` reads back; alpha is dropped, since a background is
	/// drawn opaque here anyway.
	var css: String {
		func byte(_ v: Double) -> String { String(format: "%02x", Int((min(max(v, 0), 1) * 255).rounded())) }
		return "#" + byte(red) + byte(green) + byte(blue)
	}
}

#if DEBUG
#Preview("Fixture screen") {
	NavigationStack {
		TerminalScreen(sessionID: FakeTerminalBackend.sessionID, title: "example-project", backend: FakeTerminalBackend())
	}
}

#Preview("Refused password") {
	NavigationStack {
		TerminalScreen(sessionID: FakeTerminalBackend.sessionID, title: "example-project", backend: FakeTerminalBackend(screenError: .unauthorized("The control password was not accepted.")))
	}
}
#endif
