import SwiftUI

/// One computer's name, address, passcode and control password, and Test connection.
/// Settings shows the current computer's; `ComputerScreen` any other's.
struct ComputerFields: View {
	@Environment(GrantsWatcher.self) private var grants
	let id: UUID
	@Environment(SettingsStore.self) private var settings
	@State private var testing = false
	@State private var result: ConnectionResult?

	private var address: Binding<String> {
		Binding(get: { settings.computer(id)?.address ?? "" }, set: { settings.setAddress($0, for: id) })
	}

	var body: some View {
		Section {
			TextField(Computer.defaultName(for: settings.computer(id)?.address ?? "") ?? "Name", text: Binding(
				get: { settings.computer(id)?.name ?? "" }, set: { settings.rename(id, to: $0) }))
				.textInputAutocapitalization(.words)
				.autocorrectionDisabled()
				.accessibilityIdentifier("computer-name")
			TextField("mymac.tailnet-name.ts.net", text: address)
				.keyboardType(.URL)
				.textContentType(.URL)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()
				.accessibilityIdentifier("address")
			addressStatus
		} header: {
			Text("Server")
		} footer: {
			Text("The name is yours to choose; left empty, the address's host is used. The address is the computer's, as the browser opens it. Without a port, \(String(ServerAddress.defaultPort)) is used.")
		}
		.onChange(of: settings.computer(id)?.address) { result = nil }

		// Two password fields side by side read to iOS as "new password / confirm", and
		// it covers both with Automatic Strong Password and fills them itself — measured
		// in the simulator: four digits typed, one arrived. Neither is an account
		// password. The passcode is four digits shown on the Mac, so a number pad and the
		// one-time-code type, which iOS never offers a strong password for; the control
		// password gets a section of its own, so the pair is not a pair any more.
		Section {
			SecureField("Passcode", text: Binding(get: { settings.passcode(for: id) }, set: { settings.setPasscode($0, for: id) }))
				.textContentType(.oneTimeCode)
				.keyboardType(.numberPad)
				.accessibilityIdentifier("passcode")
		} header: {
			Text("Passcode")
		} footer: {
			Text("The four digits the browser asks for.")
		}

		Section {
			SecureField("Control password", text: Binding(
				get: { settings.controlPassword(for: id) }, set: { settings.setControlPassword($0, for: id) }))
				.textContentType(.password)
				.accessibilityIdentifier("control-password")
			// Beside the password it uses: approving needs it, and this is where someone
			// who turned control on looks for what else control does.
			NavigationLink(value: Route.allGrants) {
				HStack {
					Label("Control requests", systemImage: "desktopcomputer")
					Spacer()
					// As last read on the home screen: nothing is read while Settings is open.
					GrantsCount(count: grants.count)
				}
			}
			.accessibilityIdentifier("control-requests")
		} header: {
			Text("Control")
		} footer: {
			Text("Lets you type, press keys, start sessions and let another computer take control. Both are kept in this iPhone's Keychain, for this computer only.")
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
			.disabled(settings.client(for: id) == nil || testing)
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
	}

	@ViewBuilder private var addressStatus: some View {
		switch ServerAddress.parse(settings.computer(id)?.address ?? "") {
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
		guard let client = settings.client(for: id) else { return }
		testing = true
		result = nil
		// Its own GuildhallAPI, not the list's: the test must sign in with what is in
		// the fields now, and must not reset the list's control latch behind its back.
		// The session id it gets is stored, so the list picks it up on its next sign-in.
		result = await ConnectionTest.run(GuildhallAPI(
			client: client, store: KeychainSidStore(computer: id, base: client.base, keychain: settings.keychain)))
		testing = false
	}
}

/// A saved computer that is not necessarily the current one: from Manage, from Add
/// computer, and from a link naming a computer the phone did not know.
struct ComputerScreen: View {
	let id: UUID
	@Environment(SettingsStore.self) private var settings

	var body: some View {
		if let computer = settings.computer(id) {
			Form {
				ComputerFields(id: id)
				if computer.id != settings.currentID {
					Section {
						Button("Use this computer") { settings.select(id) }
							.accessibilityIdentifier("use-computer")
					} footer: {
						Text("The sessions list, terminals and history show the computer in use. Control requests come from every computer either way.")
					}
				}
			}
			.navigationTitle(computer.displayName)
		} else {
			ContentUnavailableView("Removed", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
		}
	}
}

/// The saved computers: which is in use, rename by opening, remove by swiping, add.
struct ComputersView: View {
	@Environment(SettingsStore.self) private var settings
	@Environment(Connections.self) private var connections
	@Environment(AppRouter.self) private var router

	var body: some View {
		List {
			Section {
				ForEach(settings.computers) { computer in
					NavigationLink(value: Route.computer(computer.id)) {
						ComputerRow(computer: computer, current: computer.id == settings.currentID)
					}
				}
				.onDelete { offsets in
					for id in offsets.map({ settings.computers[$0].id }) {
						connections.forget(id)
						settings.remove(id)
					}
				}
			} footer: {
				Text("Removing a computer deletes its passcode and control password from this iPhone.")
			}
			Section {
				Button("Add computer…") { router.show(.computer(settings.add().id)) }
					.accessibilityIdentifier("add-computer")
			}
		}
		.navigationTitle("Computers")
		.toolbar { EditButton() }
	}
}

/// A computer's name with its address under it, and a check when it is the one in use.
struct ComputerRow: View {
	let computer: Computer
	let current: Bool

	var body: some View {
		HStack {
			VStack(alignment: .leading, spacing: 2) {
				Text(computer.displayName)
				Text(computer.address.isEmpty ? "No address yet" : computer.address)
					.font(.footnote.monospaced())
					.foregroundStyle(.secondary)
			}
			Spacer()
			if current {
				Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("In use")
			}
		}
		.accessibilityElement(children: .combine)
		.accessibilityIdentifier("computer-row")
	}
}
