import SwiftUI

@main
struct GuildhallApp: App {
	@State private var router = AppRouter()
	@State private var settings = GuildhallApp.makeSettings()
	@State private var sessions = SessionStore()

	/// UI tests launch with `-ui-testing` and get empty settings stored under
	/// separate names, so a test run never reads or overwrites a simulator's real
	/// address and passwords, and every run starts from the same blank state.
	static func makeSettings() -> SettingsStore {
		guard ProcessInfo.processInfo.arguments.contains("-ui-testing") else { return SettingsStore() }
		let suite = "dev.guildhall.app.ui-testing"
		let defaults = UserDefaults(suiteName: suite)!
		defaults.removePersistentDomain(forName: suite)
		let keychain = Keychain(service: suite)
		try? keychain.delete(SettingsStore.passcodeAccount)
		try? keychain.delete(SettingsStore.controlPasswordAccount)
		return SettingsStore(defaults: defaults, keychain: keychain)
	}

	var body: some Scene {
		WindowGroup {
			RootView()
				.environment(router)
				.environment(settings)
				.environment(sessions)
				.onOpenURL { router.open($0) }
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
					case .grants:
						GrantsScreen()
					}
				}
		}
		.modifier(SessionFeedDriver())
	}
}
