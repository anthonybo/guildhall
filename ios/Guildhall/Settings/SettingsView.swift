import SwiftUI

struct SettingsView: View {
	@Environment(SettingsStore.self) private var settings
	@Environment(SessionStore.self) private var sessions
	@State private var testing = false
	@State private var result: ConnectionResult?

	var body: some View {
		@Bindable var settings = settings
		Form {
			Section {
				TextField("mymac.tailnet-name.ts.net", text: $settings.address)
					.keyboardType(.URL)
					.textContentType(.URL)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.accessibilityIdentifier("address")
				addressStatus
			} header: {
				Text("Server")
			} footer: {
				Text("Your Mac's address, as the browser opens it. Without a port, \(String(ServerAddress.defaultPort)) is used.")
			}

			// Two password fields side by side read to iOS as "new password / confirm", and
			// it covers both with Automatic Strong Password and fills them itself — measured
			// in the simulator: four digits typed, one arrived. Neither is an account
			// password. The passcode is four digits shown on the Mac, so a number pad and the
			// one-time-code type, which iOS never offers a strong password for; the control
			// password gets a section of its own, so the pair is not a pair any more.
			Section {
				SecureField("Passcode", text: $settings.passcode)
					.textContentType(.oneTimeCode)
					.keyboardType(.numberPad)
					.accessibilityIdentifier("passcode")
			} header: {
				Text("Passcode")
			} footer: {
				Text("The four digits the browser asks for.")
			}

			Section {
				SecureField("Control password", text: $settings.controlPassword)
					.textContentType(.password)
					.accessibilityIdentifier("control-password")
				// Beside the password it uses: approving needs it, and this is where someone
				// who turned control on looks for what else control does.
				NavigationLink(value: Route.grants) {
					Label("Control requests", systemImage: "desktopcomputer")
				}
				.accessibilityIdentifier("control-requests")
			} header: {
				Text("Control")
			} footer: {
				Text("Lets you type, press keys, start sessions and let another computer take control. Both are kept in this iPhone's Keychain.")
			}

			Section {
				Button {
					Task { await test() }
				} label: {
					HStack {
						Text("Test connection")
						Spacer()
						if testing { ProgressView() }
					}
				}
				.disabled(settings.client == nil || testing)
				.accessibilityIdentifier("test-connection")
				if let result {
					// The verdict bold, what it found beneath it in secondary text; color only
					// on the symbol, because green and orange text on white are near 2:1.
					// One `Text`, so the tests still find a single static text with all of it.
					Label {
						Text(result.headline).fontWeight(.semibold)
							+ Text(verbatim: "\n")
							+ Text(result.detail).font(.subheadline).foregroundStyle(.secondary)
					} icon: {
						Image(systemName: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
							.foregroundStyle(result.ok ? Color.green : Color.orange)
					}
					.accessibilityIdentifier("test-result")
				}
			}

			Section {
				LabeledContent("This app", value: AppBuild.current)
					.accessibilityIdentifier("app-version")
				LabeledContent("guildhall on the Mac", value: sessions.serverVersion ?? "Not connected")
					.accessibilityIdentifier("server-version")
			} header: {
				Text("Version")
			} footer: {
				if let server = sessions.serverVersion, AppBuild.number(server) != AppBuild.number(AppBuild.current) {
					Text("Different versions: something one has may be missing from the other. Reinstall the app, or restart guildhall on the Mac.")
				}
			}

			if let error = settings.storageError {
				Section("Keychain") {
					Text(error).foregroundStyle(.red)
				}
			}
		}
		.navigationTitle("Settings")
		.onChange(of: settings.address) { result = nil }
	}

	@ViewBuilder private var addressStatus: some View {
		switch settings.addressCheck {
		case .success(let url):
			Text(url.absoluteString)
				.font(.footnote.monospaced())
				.foregroundStyle(.secondary)
				.accessibilityIdentifier("address-status")
		case .failure(let problem):
			Text(problem.message)
				.font(.footnote)
				.foregroundStyle(problem == .empty ? Color.secondary : Color.red)
				.accessibilityIdentifier("address-status")
		}
	}

	private func test() async {
		guard let client = settings.client else { return }
		testing = true
		result = nil
		// Its own GuildhallAPI, not the list's: the test must sign in with what is in
		// the fields now, and must not reset the list's control latch behind its back.
		// The session id it gets is stored, so the list picks it up on its next sign-in.
		result = await ConnectionTest.run(GuildhallAPI(client: client, store: KeychainSidStore(base: client.base)))
		testing = false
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
