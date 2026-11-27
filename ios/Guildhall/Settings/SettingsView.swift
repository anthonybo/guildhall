import SwiftUI

struct SettingsView: View {
	@Environment(SettingsStore.self) private var settings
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
				Text("The address of the Mac running guildhall, as the browser view opens it. Port \(String(ServerAddress.defaultPort)) is assumed for http when none is given.")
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
				Text("Access")
			} footer: {
				Text("The four digits the browser view asks for. Kept in this iPhone's Keychain.")
			}

			Section {
				SecureField("Control password", text: $settings.controlPassword)
					.textContentType(.password)
					.accessibilityIdentifier("control-password")
			} footer: {
				Text("Allows actions: typing, keys, starting sessions. Kept in this iPhone's Keychain.")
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
					Label(result.message, systemImage: result.ok ? "checkmark.circle" : "exclamationmark.triangle")
						.foregroundStyle(result.ok ? Color.green : Color.orange)
						.accessibilityIdentifier("test-result")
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
