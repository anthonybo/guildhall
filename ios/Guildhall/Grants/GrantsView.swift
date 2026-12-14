import SwiftUI

/// Where `guildhall://grants[?computer=…]` and Settings > Control requests land: every
/// saved computer that can be asked, or the one the link named.
struct GrantsScreen: View {
	let focus: HostPort?
	@Environment(SettingsStore.self) private var settings
	@Environment(Connections.self) private var connections

	var body: some View {
		// A fresh board whenever a computer, its address or a password changes, so a
		// section never polls with credentials that were since replaced (and their latch).
		GrantsView(board: GrantsBoard(settings: settings, connections: connections, focus: focus))
			.id(Identity(focus: focus, computers: settings.grantConnections.map { Pair(computer: $0.0, link: $0.1) },
			             saved: settings.computers))
	}

	private struct Pair: Hashable {
		let computer: Computer
		let link: Connection
	}

	private struct Identity: Hashable {
		let focus: HostPort?
		let computers: [Pair]
		let saved: [Computer]
	}
}

/// Other computers asking to control the owner's computers, and the ones that can:
/// approve with the code they printed, deny, or revoke. API.md §9.
struct GrantsView: View {
	@State private var board: GrantsBoard
	/// The request whose Approve was pressed, waiting for the second, deliberate tap.
	@State private var confirming: Confirming?
	@Environment(\.scenePhase) private var scenePhase
	@Environment(AppRouter.self) private var router
	@Environment(SettingsStore.self) private var settings
	@State private var visible = false

	struct Confirming {
		let request: PendingGrant
		let section: GrantsBoard.Section
	}

	init(board: GrantsBoard) {
		_board = State(initialValue: board)
	}

	var body: some View {
		content
			.navigationTitle("Control requests")
			.navigationBarTitleDisplayMode(.inline)
			.onAppear {
				visible = true
				board.setActive(scenePhase == .active)
				board.setVisible(true)
			}
			// Off when anything is pushed over it as well as when it is popped.
			.onDisappear {
				visible = false
				board.setVisible(false)
			}
			.onChange(of: scenePhase) { _, phase in board.setActive(phase == .active) }
			.confirmationDialog(confirmTitle, isPresented: confirmingBinding, titleVisibility: .visible, presenting: confirming) { c in
				Button("Approve for \(GrantsModel.label(minutes: c.section.model.minutes(for: c.request)))") {
					Task { await c.section.model.approve(c.request) }
				}
				.accessibilityIdentifier("grant-confirm")
				Button("Cancel", role: .cancel) {}
			} message: { c in
				Text("Only if \(c.request.code) is the code the other computer printed. It will be able to read and type into every session on \(c.section.computer.displayName) until it expires or you revoke it.")
			}
	}

	/// Names the computer being given away as well as the one asking: with two computers
	/// saved, "this computer" no longer says which.
	private var confirmTitle: String {
		guard let confirming else { return "" }
		return "Let \(confirming.request.from) control \(confirming.section.computer.displayName)?"
	}

	private var confirmingBinding: Binding<Bool> {
		Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
	}

	@ViewBuilder private var content: some View {
		if board.sections.isEmpty && board.focus == nil {
			ContentUnavailableView {
				Label("No computer to ask", systemImage: "desktopcomputer")
			} description: {
				Text("Add a computer's address, passcode and control password in Settings.")
			}
			.accessibilityIdentifier("grants-none")
		} else {
			TimelineView(.periodic(from: .now, by: 5)) { context in
				List {
					linkNotice
					ForEach(board.shown) { section in
						ComputerGrants(section: section, showsName: board.saved.count > 1 || board.focus != nil, now: context.date) {
							confirming = Confirming(request: $0, section: section)
						}
					}
					if board.focus != nil && !board.showingAll && board.sections.count > board.shown.count {
						Section {
							Button("Show every computer") { board.showAll(visible: visible) }
								.accessibilityIdentifier("grants-show-all")
						}
					}
				}
			}
		}
	}

	/// What to do when the link's computer cannot be asked from here.
	@ViewBuilder private var linkNotice: some View {
		if let computer = board.incompleteFocus {
			Section {
				Text("\(computer.displayName) needs its passcode and control password before its requests can be read.")
				Button("Open \(computer.displayName)") { router.show(.computer(computer.id)) }
					.accessibilityIdentifier("grants-open-computer")
			}
		} else if let unknown = board.unknownFocus {
			// No "Add" here. Anyone can make this link (a web page, a message, anything that can
			// post to the notification topic), and a one-tap Add straight into a form asking for
			// the passcode and control password is how those would be typed into a server the
			// attacker chose (security review). Adding a computer stays a deliberate act in Settings.
			Section {
				Text("\(unknown.description) is not one of your computers, so nothing was asked of it. If it is yours, add it in Settings › Computers; if you do not recognize it, ignore this.")
					.accessibilityIdentifier("grants-unknown-computer")
			}
		}
	}
}

/// One computer's requests: its state, who is asking, and who has control.
private struct ComputerGrants: View {
	let section: GrantsBoard.Section
	let showsName: Bool
	let now: Date
	let approve: (PendingGrant) -> Void

	private var model: GrantsModel { section.model }

	var body: some View {
		Section {
			status
			if model.list.pending.isEmpty && !model.halted {
				Text(model.status == .loading ? "Reading requests…" : "No computer is asking.")
					.foregroundStyle(.secondary)
					.accessibilityIdentifier("grants-empty")
			}
			ForEach(model.list.pending) { request in
				PendingRow(request: request, model: model, now: now) { approve(request) }
			}
			ForEach(model.list.active) { grant in
				ActiveRow(grant: grant, model: model, now: now)
			}
		} header: {
			if showsName {
				VStack(alignment: .leading, spacing: 2) {
					Text(section.computer.displayName).font(.headline).textCase(nil)
					Text(section.address).font(.caption.monospaced()).textCase(nil)
				}
				.accessibilityElement(children: .combine)
				.accessibilityIdentifier("grants-computer")
			} else {
				Text("Asking for control")
			}
		} footer: {
			if !model.list.pending.isEmpty {
				Text("Approve only if the code matches what the other computer printed. An approved computer can type into every session.")
			}
		}
	}

	@ViewBuilder private var status: some View {
		if case .stopped(let message) = model.status {
			VStack(alignment: .leading, spacing: 8) {
				Label(message, systemImage: "lock.fill")
				Text("Nothing more will be read from this computer until this is fixed.")
					.font(.footnote).foregroundStyle(.secondary)
				Button("Try again") { model.resume() }
					.buttonStyle(.bordered)
					.accessibilityIdentifier("grants-retry")
			}
		}
		if let error = model.actionError {
			Label(error, systemImage: "exclamationmark.triangle.fill")
				.foregroundStyle(.red)
				.accessibilityIdentifier("grants-error")
		}
		if case .trouble(let message) = model.status {
			Label(message, systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
		}
	}
}
