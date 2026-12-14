import SwiftUI

/// The address it asked from, and "says it is mac-mini" under it when it gave a name.
struct Asker: View {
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

struct PendingRow: View {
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

struct ActiveRow: View {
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
