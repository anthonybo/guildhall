import SwiftUI

@main
struct GuildhallApp: App {
	@State private var router = AppRouter()
	@State private var settings: SettingsStore
	@State private var connections: Connections
	@State private var sessions: SessionStore
	@State private var grants: GrantsWatcher

	init() {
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
				.onOpenURL { router.open($0) }
				.task { if let link = UITesting.link { router.open(link) } }
		}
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
	}
}
