import SwiftUI

/// The process list as a sheet that opens at half height — a small box over whatever is
/// on screen, as the owner asked of the browser's — and pulls up to full. Busiest first;
/// swipe a row, or press its End, and confirm by name.
struct ProcessesSheet: View {
	@Environment(ProcessesModel.self) private var model
	@Environment(\.dismiss) private var dismiss
	@State private var query = ""
	@State private var confirming: DesktopAPI.Process?

	var body: some View {
		NavigationStack {
			List {
				if let note = model.note {
					Section {
						Text(note).font(.footnote).foregroundStyle(.secondary)
						if model.halted {
							Button("Try again") { Task { await model.retry() } }
						}
					}
				}
				if let outcome = model.outcome {
					Section { Text(outcome).font(.footnote) }
				}
				ForEach(ProcessesModel.shown(model.list, matching: query)) { p in
					row(p)
				}
			}
			.listStyle(.plain)
			.overlay {
				if !model.loaded && model.note == nil { ProgressView() }
				else if model.loaded && ProcessesModel.shown(model.list, matching: query).isEmpty {
					ContentUnavailableView.search(text: query)
				}
			}
			.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name or window")
			.navigationTitle("Processes")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .topBarTrailing) {
					Button("Done") { dismiss() }
						.accessibilityIdentifier("processes-done")
				}
			}
			.confirmationDialog(confirming.map { "End \($0.name)?" } ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
			                    titleVisibility: .visible, presenting: confirming) { p in
				Button("End \(p.name)", role: .destructive) { Task { await model.end(p) } }
					.accessibilityIdentifier("processes-confirm-end")
			} message: { p in
				// String(), or a pid reads "4,100" (measured in the simulator).
				Text("It is closed at once, with no chance to save. Pid \(String(p.pid)).")
			}
		}
		.presentationDetents([.medium, .large])
		.presentationDragIndicator(.visible)
		.presentationBackgroundInteraction(.enabled(upThrough: .medium))
		.onAppear { model.setVisible(true) }
		.onDisappear { model.setVisible(false) }
	}

	private func row(_ p: DesktopAPI.Process) -> some View {
		HStack(spacing: 10) {
			VStack(alignment: .leading, spacing: 2) {
				Text(p.name).font(.body).lineLimit(1)
				if let title = p.title {
					Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
				}
			}
			Spacer(minLength: 8)
			VStack(alignment: .trailing, spacing: 2) {
				Text(p.cpu.map { String(format: $0 < 10 ? "%.1f%%" : "%.0f%%", $0) } ?? "–")
				Text(p.mb >= 1024 ? String(format: "%.1f GB", Double(p.mb) / 1024) : "\(p.mb) MB")
			}
			.font(.caption.monospacedDigit())
			.foregroundStyle(.secondary)
			if model.ending == p.pid {
				ProgressView().controlSize(.small)
			} else if p.locked == nil {
				Button("End") { confirming = p }
					.buttonStyle(.bordered)
					.tint(.red)
					.controlSize(.small)
					.accessibilityLabel("End \(p.name)")
			} else {
				Image(systemName: "lock.fill")
					.foregroundStyle(.tertiary)
					.accessibilityLabel(p.locked ?? "Cannot be ended")
			}
		}
		.swipeActions(edge: .trailing, allowsFullSwipe: false) {
			if p.locked == nil {
				Button("End", role: .destructive) { confirming = p }
			}
		}
		.accessibilityElement(children: .combine)
	}
}
