import SwiftUI

/// A session's live terminal: the screen, the answer keys, and a box that types into
/// it. The public entry to this folder.
///
/// Give it `.id(sessionID)` where it is shown if the same view can be reused for
/// another session; the model belongs to one session for its whole life.
struct TerminalScreen: View {
	let title: String
	@State private var model: TerminalModel
	@State private var cramped = false
	/// Wrapped is the default, as in the browser (`web/termstate.ts:29-42`): what you
	/// open this to do is read what the session said.
	@AppStorage("terminal.wrapped") private var wrapped = true
	@Environment(\.scenePhase) private var scenePhase

	init(sessionID: String, title: String, backend: any TerminalBackend) {
		self.title = title
		_model = State(initialValue: TerminalModel(sessionID: sessionID, backend: backend))
	}

	var body: some View {
		VStack(spacing: 0) {
			screen
				.frame(maxWidth: .infinity, maxHeight: .infinity)
			Divider()
			TerminalNote(model: model)
			TerminalKeyBar(model: model)
			TerminalComposer(model: model)
		}
		.navigationTitle(title)
		.navigationBarTitleDisplayMode(.inline)
		.toolbar {
			if cramped {
				ToolbarItem(placement: .topBarTrailing) {
					Button(wrapped ? "Wrapped" : "Exact") { wrapped.toggle() }
						.accessibilityHint(wrapped ? "Lines are reflowed to fit. Tap for the true grid." : "The true grid. Tap to fit it to the screen.")
						.accessibilityIdentifier("terminal-mode")
				}
			}
		}
		.onAppear { model.start() }
		.onDisappear { model.stop() }
		// Not polling in the background: nobody is looking, and iOS would suspend the
		// requests anyway. Back in front it reads at once.
		.onChange(of: scenePhase) { _, phase in
			if phase == .active { model.start() } else { model.stop() }
		}
	}

	@ViewBuilder private var screen: some View {
		switch model.status {
		case .stopped(let error):
			stopped(error)
		default:
			if let grid = model.grid {
				TerminalGridView(grid: grid, preferWrapped: wrapped, cramped: $cramped)
					.overlay(alignment: .top) { trouble }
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
			Button("Try again") { model.resume() }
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
