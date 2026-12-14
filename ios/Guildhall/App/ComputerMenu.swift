import SwiftUI

/// The computer switcher: every saved computer with a check on the one in use, then Add
/// and Manage. One tap from the sessions list, because switching is the point of having
/// two. Switching changes `SettingsStore.currentID`, which `SessionFeedDriver` follows.
struct ComputerMenu: View {
	@Environment(SettingsStore.self) private var settings
	@Environment(AppRouter.self) private var router

	var body: some View {
		Menu {
			// A Picker inside a Menu draws the check mark on the one in use.
			Picker("Computer", selection: Binding(get: { settings.currentID }, set: { settings.select($0) })) {
				ForEach(settings.computers) { computer in
					Text(computer.displayName).tag(computer.id)
				}
			}
			Divider()
			Button {
				router.show(.computer(settings.add().id))
			} label: {
				Label("Add computer…", systemImage: "plus")
			}
			Button {
				router.show(.computers)
			} label: {
				Label("Manage…", systemImage: "list.bullet")
			}
		} label: {
			Label("Computer: \(settings.current.displayName)", systemImage: "desktopcomputer")
		}
		.accessibilityIdentifier("computer-menu")
	}
}
