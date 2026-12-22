import SwiftUI

/// "Desktop" and "Processes" for the computer on screen, in the home screen's computer
/// menu. A session's top bar has the same two buttons side by side, as the browser does.
struct DesktopMenuItems: View {
	@Environment(SessionStore.self) private var store

	var body: some View {
		Section("This computer") {
			DesktopButton()
			ProcessesButton()
		}
		.disabled(store.api == nil)
	}
}

/// Opens or closes the live picture of the computer's screen.
struct DesktopButton: View {
	@Environment(SessionStore.self) private var store
	@Environment(DesktopModel.self) private var desktop

	var body: some View {
		Button {
			if let api = store.api { desktop.open ? desktop.close() : desktop.show(api) }
		} label: {
			// Live video, so a screen with a play mark. Not a monitor: that is the computer
			// switcher (ComputerMenu), and the two were read as one button (B-42).
			Label(desktop.open ? "Hide Desktop" : "Desktop", systemImage: "play.rectangle")
		}
		.accessibilityIdentifier("open-desktop")
	}
}

/// Opens the list of programs running on the computer.
struct ProcessesButton: View {
	@Environment(SessionStore.self) private var store
	@Environment(ProcessesModel.self) private var processes

	var body: some View {
		Button {
			if let api = store.api { processes.show(api) }
		} label: {
			Label("Processes", systemImage: "list.bullet.rectangle")
		}
		.accessibilityIdentifier("open-processes")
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
