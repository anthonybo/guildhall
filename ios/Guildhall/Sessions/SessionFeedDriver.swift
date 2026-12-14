import SwiftUI

/// Connects the store to the settings and to the app's lifecycle.
///
/// The settings are applied when the app starts and when Settings is closed, never
/// while it is open: every changed passcode is a sign-in, and signing in with each
/// half-typed digit would spend the five free tries before the person finished typing.
struct SessionFeedDriver: ViewModifier {
	@Environment(SessionStore.self) private var store
	@Environment(SettingsStore.self) private var settings
	@Environment(AppRouter.self) private var router
	@Environment(\.scenePhase) private var phase

	func body(content: Content) -> some View {
		content
			.task { apply() }
			.onChange(of: router.path) { apply() }
			// The switcher on the home screen changes the computer without moving the path.
			.onChange(of: settings.currentID) { apply() }
			.onChange(of: phase) { _, phase in
				// Background only: `.inactive` is also pulling down Control Center or
				// the app switcher passing over, and dropping the stream for those
				// would reconnect for nothing.
				store.setActive(phase != .background)
				if phase == .active { apply() }
			}
	}

	private func apply() {
		// Not while Settings or a computer's form is on TOP, where the typing happens. A screen pushed over it
		// (Control requests) means the person has finished typing and needs the new
		// connection: with `contains`, that screen kept the old password, or had none.
		if let top = router.path.last, top.isForm { return }
		store.configure(connection: settings.currentConnection)
	}
}
