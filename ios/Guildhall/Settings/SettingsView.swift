import SwiftUI

struct SettingsView: View {
	@Environment(SettingsStore.self) private var settings
	@Environment(SessionStore.self) private var sessions
	@Environment(AppRouter.self) private var router

	var body: some View {
		Form {
			// Only once there is a second computer: with one, the list is a row repeating
			// the fields below it.
			if settings.computers.count > 1 {
				Section {
					ForEach(settings.computers) { computer in
						Button { settings.select(computer.id) } label: {
							ComputerRow(computer: computer, current: computer.id == settings.currentID)
						}
						.foregroundStyle(.primary)
					}
				} header: {
					Text("Computers")
				} footer: {
					Text("The sessions list, terminals and history show the computer in use. Below are its settings.")
				}
			}
			Section {
				Button("Add computer…") { router.show(.computer(settings.add().id)) }
					.accessibilityIdentifier("add-computer")
				NavigationLink(value: Route.computers) { Text("Manage…") }
					.accessibilityIdentifier("manage-computers")
			}

			// A fresh form per computer, so a test result never shows under another one.
			ComputerFields(id: settings.currentID)
				.id(settings.currentID)

			Section {
				LabeledContent("This app", value: AppBuild.current)
					.accessibilityIdentifier("app-version")
				LabeledContent("guildhall on \(settings.current.displayName)", value: sessions.serverVersion ?? "Not connected")
					.accessibilityIdentifier("server-version")
			} header: {
				Text("Version")
			} footer: {
				if let server = sessions.serverVersion, AppBuild.number(server) != AppBuild.number(AppBuild.current) {
					Text("Different versions: something one has may be missing from the other. Reinstall the app, or restart guildhall on the computer.")
				}
			}

			if let error = settings.storageError {
				Section("Keychain") {
					Text(error).foregroundStyle(.red)
				}
			}
		}
		.navigationTitle("Settings")
	}
}

/// The guildhall version and commit this app was built from, in the server's own shape
/// ("0.16.0 · 9ea0377"), stamped into the Info.plist at build time (project.yml).
enum AppBuild {
	static let current = describe(Bundle.main.infoDictionary ?? [:])

	static func describe(_ info: [String: Any]) -> String {
		let version = info["CFBundleShortVersionString"] as? String ?? "0.0.0"
		let commit = info["GuildhallCommit"] as? String ?? ""
		return commit.isEmpty ? version : "\(version) · \(commit)"
	}

	/// The number alone: the app and the server are often built from different commits
	/// of the same release, which is no reason to warn anyone.
	static func number(_ build: String) -> Substring {
		build.prefix { $0 != " " }
	}
}

extension ConnectionResult {
	/// The verdict in a word or three, read before anything else.
	var headline: String {
		switch self {
		case .connected(_, let control):
			switch control {
			case .accepted: "Connected"
			case .notSet, .refused: "Connected, view only"
			case .failed: "Connected"
			}
		default: "Not connected"
		}
	}

	/// The rest of `message`, without repeating the headline.
	var detail: String {
		guard case .connected(let count, let control) = self else { return message }
		let running = "\(count) \(count == 1 ? "session" : "sessions") running."
		switch control {
		case .accepted: return running + " Control password accepted."
		case .notSet: return running + " No control password entered."
		case .refused(let refusal): return running + " " + refusal.message
		case .failed(let why): return running + " Control could not be checked: \(why)"
		}
	}
}
