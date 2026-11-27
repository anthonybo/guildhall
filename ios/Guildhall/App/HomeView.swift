import SwiftUI

/// The home screen: the live session list, with new sessions and Settings in the toolbar.
struct HomeView: View {
	@Environment(AppRouter.self) private var router
	@State private var showingNew = false

	var body: some View {
		SessionListView()
			.navigationTitle("Guildhall")
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					Button {
						showingNew = true
					} label: {
						Label("New session", systemImage: "plus")
					}
					.accessibilityIdentifier("new-session")
				}
				ToolbarItem(placement: .topBarTrailing) {
					Button {
						router.show(.settings)
					} label: {
						Label("Settings", systemImage: "gearshape")
					}
					.accessibilityIdentifier("settings")
				}
			}
			.sheet(isPresented: $showingNew) {
				NewSessionSheet { id in router.show(.session(id)) }
			}
	}
}
