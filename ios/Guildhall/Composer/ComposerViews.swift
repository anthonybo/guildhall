import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The paperclip: a picture from Photos, or the one on the clipboard.
///
/// `PhotosPicker` runs out of process and hands back only what was chosen, so it needs
/// no photo-library permission and no usage string. The clipboard is read only when
/// "Paste picture" is tapped, which is the one moment iOS's paste prompt makes sense.
struct AttachButton: View {
	let composer: ComposerModel
	let disabled: Bool
	@State private var picked: [PhotosPickerItem] = []
	@State private var choosing = false

	/// Several at once, as the browser allows (`web/attach.ts:80`); four keeps a strip of
	/// chips on one line.
	static let maxPick = 4

	var body: some View {
		Menu {
			Button {
				choosing = true
			} label: {
				Label("Photo Library", systemImage: "photo.on.rectangle")
			}
			Button {
				paste()
			} label: {
				Label("Paste Picture", systemImage: "doc.on.clipboard")
			}
			.accessibilityIdentifier("composer-paste")
		} label: {
			Image(systemName: "paperclip")
				.frame(width: 36, height: 36)
		}
		.buttonStyle(.bordered)
		.disabled(disabled)
		.accessibilityLabel("Attach a picture")
		.accessibilityIdentifier("composer-attach")
		// `.current`: the photo as stored, not transcoded for compatibility first, since
		// ImagePrep converts whatever the server would refuse anyway.
		.photosPicker(
			isPresented: $choosing, selection: $picked, maxSelectionCount: Self.maxPick,
			matching: .images, preferredItemEncoding: .current)
		.onChange(of: picked) { _, items in
			guard !items.isEmpty else { return }
			// Cleared, so choosing the same picture again still counts as a change.
			picked = []
			for item in items {
				// The bytes as stored, HEIC included; ImagePrep converts what the server would
				// refuse.
				composer.attach { try await item.loadTransferable(type: Data.self) }
			}
		}
	}

	/// The clipboard's picture, as its own bytes where it has a type the server knows,
	/// else as PNG. `hasImages` is checked first because it does not trigger the paste
	/// prompt; reading does.
	private func paste() {
		let board = UIPasteboard.general
		guard board.hasImages else {
			composer.attach { throw ComposerModel.Unavailable("There is no picture on the clipboard.") }
			return
		}
		let types: [UTType] = [.png, .jpeg, .gif, .webP, .heic]
		let raw = types.lazy.compactMap { board.data(forPasteboardType: $0.identifier) }.first ?? board.image?.pngData()
		composer.attach { raw }
	}
}

/// The chips above the message box: one per picture, with its thumbnail, a spinner
/// while it is on its way, and an ✕ to take it out again.
struct AttachmentStrip: View {
	let composer: ComposerModel

	var body: some View {
		if !composer.attachments.isEmpty {
			ScrollView(.horizontal, showsIndicators: false) {
				HStack(spacing: 8) {
					ForEach(composer.attachments) { chip in
						AttachmentChip(chip: chip) { composer.remove(chip.id) }
					}
				}
				.padding(.horizontal, 8)
			}
			.padding(.vertical, 4)
			.accessibilityIdentifier("composer-attachments")
		}
	}
}

private struct AttachmentChip: View {
	let chip: ComposerModel.Attachment
	let remove: () -> Void

	var body: some View {
		HStack(spacing: 6) {
			preview
				.frame(width: 44, height: 44)
				.clipShape(RoundedRectangle(cornerRadius: 6))
			if case .failed(let why) = chip.state {
				Text(why)
					.font(.caption2)
					.foregroundStyle(.red)
					.lineLimit(2)
					.frame(maxWidth: 180, alignment: .leading)
			}
			Button(action: remove) {
				Image(systemName: "xmark.circle.fill")
					.font(.system(size: 18))
					.foregroundStyle(.secondary)
					.frame(width: 28, height: 44)
			}
			.buttonStyle(.plain)
			.accessibilityLabel(removeLabel)
			.accessibilityIdentifier("composer-remove-attachment")
		}
		.padding(4)
		.background(RoundedRectangle(cornerRadius: 8).fill(Color(uiColor: .secondarySystemBackground)))
		.accessibilityElement(children: .contain)
		.accessibilityLabel(stateLabel)
	}

	@ViewBuilder private var preview: some View {
		ZStack {
			if let data = chip.thumbnail, let image = UIImage(data: data) {
				Image(uiImage: image)
					.resizable()
					.scaledToFill()
			} else {
				Color(uiColor: .tertiarySystemFill)
				Image(systemName: chip.state == .preparing ? "photo" : "exclamationmark.triangle")
					.foregroundStyle(.secondary)
			}
			if chip.state == .preparing || chip.state == .uploading {
				Color.black.opacity(0.35)
				ProgressView()
					.tint(.white)
			}
		}
	}

	private var stateLabel: String {
		switch chip.state {
		case .preparing: "Picture, getting ready"
		case .uploading: "Picture, uploading"
		case .attached: "Picture, attached"
		case .failed(let why): "Picture not attached: \(why)"
		}
	}

	private var removeLabel: String {
		switch chip.state {
		case .preparing, .uploading: "Stop attaching this picture"
		case .attached: "Take this picture out of the message"
		case .failed: "Dismiss"
		}
	}
}

/// The commands matching what follows the slash, above the message box, while the
/// draft is a command still being written. A tap completes the name; it never sends.
struct SlashMenuList: View {
	let composer: ComposerModel
	let draft: String

	var body: some View {
		if let hits = composer.menu(for: draft) {
			VStack(alignment: .leading, spacing: 0) {
				Text(header(hits.count))
					.font(.caption2)
					.foregroundStyle(.secondary)
					.padding(.horizontal, 12)
					.padding(.vertical, 4)
				ScrollView {
					LazyVStack(alignment: .leading, spacing: 0) {
						ForEach(hits, id: \.self) { command in
							row(command)
							Divider().padding(.leading, 12)
						}
					}
				}
				// About five rows: enough to choose from without pushing the screen being
				// answered off the top while the keyboard is up.
				.frame(maxHeight: 250)
				.fixedSize(horizontal: false, vertical: true)
			}
			.background(Color(uiColor: .systemBackground))
			.overlay(alignment: .top) { Divider() }
			.accessibilityIdentifier("slash-menu")
		}
	}

	private func header(_ shown: Int) -> String {
		if composer.loadingCommands, composer.commands == nil { return "Loading commands…" }
		if let error = composer.commandsError, composer.commands == nil { return error }
		let total = composer.commands?.count ?? 0
		if total == 0 { return "No commands found on this machine" }
		if shown == 0 { return "Nothing matching \"\(SlashMenuRules.query(in: draft) ?? "")\"" }
		return SlashMenuRules.count(shown: shown, of: total)
	}

	private func row(_ command: SlashCommand) -> some View {
		Button {
			composer.pick(command)
		} label: {
			VStack(alignment: .leading, spacing: 2) {
				HStack(alignment: .firstTextBaseline) {
					Text("/\(command.name)")
						.font(.system(size: 15, weight: .semibold, design: .monospaced))
						.lineLimit(1)
					Spacer(minLength: 8)
					if !command.scope.isEmpty {
						Text(command.scope)
							.font(.caption2)
							.foregroundStyle(.secondary)
					}
				}
				if !command.description.isEmpty {
					// One line: two made the browser's rows a third of the list each.
					Text(command.description)
						.font(.caption)
						.foregroundStyle(.secondary)
						.lineLimit(1)
				}
			}
			.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
			.padding(.horizontal, 12)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.accessibilityIdentifier("slash-\(command.name)")
	}
}
