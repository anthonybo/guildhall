import SwiftUI

/// The computer switcher: every saved computer with a check on the one in use, then Add
/// and Manage. One tap from the sessions list, because switching is the point of having
/// two. Switching changes `SettingsStore.currentID`, which `SessionFeedDriver` follows.
struct ComputerMenu: View {
	@Environment(SettingsStore.self) private var settings
	@Environment(AppRouter.self) private var router
	@Environment(GrantsWatcher.self) private var grants

	var body: some View {
		Menu {
			// A Picker inside a Menu draws the check mark on the one in use.
			Picker("Computer", selection: Binding(get: { settings.currentID }, set: { settings.select($0) })) {
				ForEach(settings.computers) { computer in
					Text(computer.displayName).tag(computer.id)
				}
			}
			DesktopMenuItems()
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
			// The count of control requests waiting on any computer, on the button that
			// leads to the computers. Not a Label with an overlay: iOS 26's toolbar draws a
			// Label as its icon alone and the overlay never showed (simulator screenshot).
			ZStack(alignment: .topTrailing) {
				Image(systemName: "desktopcomputer")
				GrantsCount(count: grants.count).offset(x: 11, y: -7)
			}
			.accessibilityElement(children: .ignore)
			.accessibilityLabel("Computer: \(settings.current.displayName)")
		}
		.accessibilityIdentifier("computer-menu")
		.accessibilityValue(grants.count > 0 ? "\(grants.count) asking for control" : "")
	}
}
