import SwiftUI

/// Where `guildhall://grants` and Settings > Control requests land: the store's
/// connection, or why there is none.
struct GrantsScreen: View {
	@Environment(SessionStore.self) private var store

	var body: some View {
		if let api = store.api {
			// A fresh model per connection, so a changed address or password never polls
			// with the old one's latch (as SessionScreen does).
			GrantsView(api: GrantsAPI(api))
				.id(ObjectIdentifier(api))
		} else {
			ContentUnavailableView("Not connected", systemImage: "wifi.slash", description: Text("Add the Mac's address and passcode in Settings."))
				.navigationTitle("Control requests")
		}
	}
}

/// Other computers asking to control this Mac, and the ones that can: approve with the
/// code they printed, deny, or revoke. API.md §9.
struct GrantsView: View {
	@State private var model: GrantsModel
	/// The request whose Approve was pressed, waiting for the second, deliberate tap.
	@State private var confirming: PendingGrant?
	@Environment(\.scenePhase) private var scenePhase

	init(api: GrantsAPI) {
		_model = State(initialValue: GrantsModel(api: api))
	}

	init(model: GrantsModel) {
		_model = State(initialValue: model)
	}

	var body: some View {
		content
			.navigationTitle("Control requests")
			.navigationBarTitleDisplayMode(.inline)
			.onAppear {
				model.setActive(scenePhase == .active)
				model.setVisible(true)
			}
			// Off when anything is pushed over it as well as when it is popped.
			.onDisappear { model.setVisible(false) }
			.onChange(of: scenePhase) { _, phase in model.setActive(phase == .active) }
			.confirmationDialog(confirmTitle, isPresented: confirmingBinding, titleVisibility: .visible, presenting: confirming) { request in
				Button("Approve for \(GrantsModel.label(minutes: model.minutes(for: request)))") {
					Task { await model.approve(request) }
				}
				.accessibilityIdentifier("grant-confirm")
				Button("Cancel", role: .cancel) {}
			} message: { request in
				Text("Only if \(request.code) is the code the other computer printed. It will be able to read and type into every session until it expires or you revoke it.")
			}
	}

	private var confirmTitle: String {
		guard let confirming else { return "" }
		// "computer", not "Mac": the server also runs on a Windows PC (B-18), and the
		// notification that led here says "control this one".
		return "Let \(confirming.from) control this computer?"
	}

	private var confirmingBinding: Binding<Bool> {
		Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
	}

	@ViewBuilder private var content: some View {
		switch model.status {
		case .stopped(let message):
			ContentUnavailableView {
				Label(message, systemImage: "lock.fill")
			} description: {
				Text("Nothing more will be read until this is fixed.")
			} actions: {
				Button("Try again") { model.resume() }
					.accessibilityIdentifier("grants-retry")
			}
		case .loading where model.list.pending.isEmpty && model.list.active.isEmpty:
			ProgressView("Reading requests…")
		default:
			if model.list.pending.isEmpty && model.list.active.isEmpty && model.actionError == nil {
				ContentUnavailableView {
					Label("No computer is asking.", systemImage: "desktopcomputer")
				} description: {
					Text(trouble ?? "When one asks, its code shows here.")
				}
				.accessibilityIdentifier("grants-empty")
			} else {
				list
			}
		}
	}

	private var trouble: String? {
		if case .trouble(let message) = model.status { return message }
		return nil
	}

	private var list: some View {
		// Ages and time left tick between reads; the list itself changes only on a read.
		TimelineView(.periodic(from: .now, by: 5)) { context in
			List {
				if let error = model.actionError {
					Section {
						Label(error, systemImage: "exclamationmark.triangle.fill")
							.foregroundStyle(.red)
							.accessibilityIdentifier("grants-error")
					}
				}
				if let trouble {
					Section {
						Label(trouble, systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
					}
				}
				Section {
					if model.list.pending.isEmpty {
						Text("No computer is asking.").foregroundStyle(.secondary)
					}
					ForEach(model.list.pending) { request in
						PendingRow(request: request, model: model, now: context.date) { confirming = request }
					}
				} header: {
					Text("Asking for control")
				} footer: {
					if !model.list.pending.isEmpty {
						Text("Approve only if the code matches what the other computer printed. An approved computer can type into every session.")
					}
				}
				if !model.list.active.isEmpty {
					Section("Has control") {
						ForEach(model.list.active) { grant in
							ActiveRow(grant: grant, model: model, now: context.date)
						}
					}
				}
			}
		}
	}
}

/// The address it asked from, and "says it is mac-mini" under it when it gave a name.
private struct Asker: View {
	let from: String
	let label: String

	var body: some View {
		VStack(alignment: .leading, spacing: 2) {
			Text(from).font(.headline.monospaced())
			if !label.isEmpty {
				Text("says it is \(label)").font(.subheadline).foregroundStyle(.secondary)
			}
		}
	}
}

private struct PendingRow: View {
	let request: PendingGrant
	let model: GrantsModel
	let now: Date
	let approve: () -> Void

	var body: some View {
		let busy = model.working.contains(request.id)
		VStack(alignment: .leading, spacing: 12) {
			HStack(alignment: .firstTextBaseline) {
				Asker(from: request.from, label: request.label)
				Spacer()
				Text("\(GrantsModel.span(model.waited(request, at: now))) ago")
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
			VStack(alignment: .leading, spacing: 0) {
				Text("Code").font(.caption).foregroundStyle(.secondary)
				// Large and spaced: it is checked digit by digit against another screen.
				Text(request.code.map(String.init).joined(separator: " "))
					.font(.system(size: 44, weight: .bold, design: .monospaced))
					.accessibilityLabel("Code \(request.code)")
					.accessibilityIdentifier("grant-code")
			}
			Picker("For", selection: Binding(get: { model.minutes(for: request) }, set: { model.choose($0, for: request) })) {
				ForEach(GrantsAPI.durations, id: \.self) { Text(GrantsModel.label(minutes: $0)).tag($0) }
			}
			.pickerStyle(.segmented)
			.accessibilityIdentifier("grant-minutes")
			HStack {
				// Bordered styles, so the two buttons in one row are two targets rather than
				// the whole row pressing both.
				Button("Deny", role: .destructive) { Task { await model.deny(request) } }
					.buttonStyle(.bordered)
					.accessibilityIdentifier("grant-deny")
				Spacer()
				if busy { ProgressView() }
				Button("Approve…", action: approve)
					.buttonStyle(.borderedProminent)
					.accessibilityIdentifier("grant-approve")
			}
			.disabled(busy)
		}
		.padding(.vertical, 6)
	}
}

private struct ActiveRow: View {
	let grant: ActiveGrant
	let model: GrantsModel
	let now: Date

	var body: some View {
		HStack {
			VStack(alignment: .leading, spacing: 4) {
				Asker(from: grant.from, label: grant.label)
				Text("\(GrantsModel.span(grant.expires / 1000 - now.timeIntervalSince1970)) left")
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
			Spacer()
			Button("Revoke", role: .destructive) { Task { await model.revoke(grant) } }
				.buttonStyle(.bordered)
				.disabled(model.working.contains(grant.id))
				.accessibilityIdentifier("grant-revoke")
		}
	}
}
