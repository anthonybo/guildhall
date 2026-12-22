import SwiftUI

/// "Desktop" and "Processes" for the computer on screen: in the computer menu on the
/// home screen and in a session's computer menu, the two places the browser has its
/// buttons (the page header and the terminal bar).
struct DesktopMenuItems: View {
	@Environment(SessionStore.self) private var store
	@Environment(DesktopModel.self) private var desktop
	@Environment(ProcessesModel.self) private var processes

	var body: some View {
		Section("This computer") {
			Button {
				if let api = store.api { desktop.open ? desktop.close() : desktop.show(api) }
			} label: {
				Label(desktop.open ? "Hide Desktop" : "Desktop", systemImage: "display")
			}
			.accessibilityIdentifier("open-desktop")
			Button {
				if let api = store.api { processes.show(api) }
			} label: {
				Label("Processes", systemImage: "list.bullet.rectangle")
			}
			.accessibilityIdentifier("open-processes")
		}
		.disabled(store.api == nil)
	}
}

/// Mounts the desktop card over every screen and the process sheet, and closes both when
/// the computer changes: they show one computer, and must not keep showing the last one.
struct DesktopDriver: ViewModifier {
	@Environment(SessionStore.self) private var store
	@Environment(DesktopModel.self) private var desktop
	@Environment(ProcessesModel.self) private var processes
	@Environment(\.scenePhase) private var scenePhase

	func body(content: Content) -> some View {
		@Bindable var processes = processes
		content
			.overlay { DesktopOverlay() }
			.sheet(isPresented: $processes.showing) { ProcessesSheet() }
			.onChange(of: store.api.map(ObjectIdentifier.init)) { _, _ in
				desktop.close()
				processes.showing = false
			}
			.onChange(of: scenePhase) { _, phase in processes.setActive(phase == .active) }
	}
}
