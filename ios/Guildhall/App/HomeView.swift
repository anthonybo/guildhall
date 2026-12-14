import SwiftUI

/// The two ways to look at the sessions: the list, or the office the browser draws.
enum HomeLayout: String, CaseIterable, Sendable {
	case list
	case office

	var title: String {
		switch self {
		case .list: "List"
		case .office: "Office"
		}
	}
}

/// The home screen: the live sessions as a list or as the office, with new sessions and
/// Settings in the toolbar.
struct HomeView: View {
	@Environment(AppRouter.self) private var router
	@Environment(SessionStore.self) private var store
	@Environment(SettingsStore.self) private var settings
	@State private var showingNew = false
	/// Kept between launches. UI tests keep it in their own defaults, which every test
	/// launch wipes (`UITesting.settings`), so a run that stops in the office never
	/// leaves the next one looking for list rows in a room.
	@AppStorage("homeLayout", store: HomeView.defaults) private var layout = HomeLayout.list

	static var defaults: UserDefaults {
		UITesting.active ? UserDefaults(suiteName: UITesting.suite)! : .standard
	}

	var body: some View {
		Group {
			// The office has nobody to seat until there are sessions: the list's empty and
			// connecting states say what to do either way.
			if layout == .office && !store.sessions.isEmpty {
				OfficeView()
			} else {
				SessionListView()
			}
		}
		// Above the list and the office alike, and outside them, so it never scrolls away.
		.safeAreaInset(edge: .top, spacing: 0) { GrantsBanner() }
		// The computer's name once there are two, so which one is on screen is never a guess.
		.navigationTitle(settings.computers.count > 1 ? settings.current.displayName : "Guildhall")
		.toolbar {
			ToolbarItem(placement: .topBarLeading) {
				Button {
					showingNew = true
				} label: {
					Label("New session", systemImage: "plus")
				}
				.accessibilityIdentifier("new-session")
			}
			ToolbarItem(placement: .principal) {
				Picker("View", selection: $layout) {
					ForEach(HomeLayout.allCases, id: \.self) { Text($0.title).tag($0) }
				}
				.pickerStyle(.segmented)
				.fixedSize()
				.accessibilityIdentifier("home-layout")
			}
			ToolbarItem(placement: .topBarTrailing) {
				ComputerMenu()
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
