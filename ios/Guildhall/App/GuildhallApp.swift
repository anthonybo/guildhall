import SwiftUI

@main
struct GuildhallApp: App {
	@State private var router = AppRouter()
	@State private var settings: SettingsStore
	@State private var connections: Connections
	@State private var sessions: SessionStore
	@State private var grants: GrantsWatcher
	@State private var desktop = DesktopModel()
	@State private var processes = ProcessesModel()

	init() {
		// Listening from the start, so it has never missed the keyboard.
		_ = KeyboardSpace.shared
		let settings = UITesting.active ? UITesting.settings() : SettingsStore()
		let connections = Connections(keychain: settings.keychain)
		_settings = State(initialValue: settings)
		_connections = State(initialValue: connections)
		_sessions = State(initialValue: SessionStore(connections: connections))
		_grants = State(initialValue: GrantsWatcher(connections: connections))
	}

	var body: some Scene {
		WindowGroup {
			RootView()
				.environment(router)
				.environment(settings)
				.environment(connections)
				.environment(sessions)
				.environment(grants)
				.environment(desktop)
				.environment(processes)
				.onOpenURL { open($0) }
				#if DEBUG
				.task { UITesting.blurOnTurn() }
				#endif
				.task { if let link = UITesting.link { open(link) } }
		}
	}

	/// A session link from another computer's notification switches to that computer
	/// first, when it is one saved here; the session screen reads the current one. A link
	/// naming a computer not saved opens on the current one, as links did before.
	private func open(_ url: URL) {
		if let named = DeepLink.sessionComputer(url), let computer = named.match(in: settings.computers) {
			settings.select(computer.id)
		}
		router.open(url)
	}
}

/// The navigation stack every screen lives in. Screens are added by giving
/// `Route` a case and this switch a destination.
struct RootView: View {
	@Environment(AppRouter.self) private var router

	var body: some View {
		@Bindable var router = router
		NavigationStack(path: $router.path) {
			HomeView()
				.navigationDestination(for: Route.self) { route in
					switch route {
					case .session(let id):
						SessionScreen(id: id)
					case .settings:
						SettingsView()
					case .grants(let focus):
						GrantsScreen(focus: focus)
					case .computer(let id):
						ComputerScreen(id: id)
					case .computers:
						ComputersView()
					}
				}
		}
		.modifier(SessionFeedDriver())
		.modifier(GrantsWatchDriver())
		.modifier(DesktopDriver())
	}
}
