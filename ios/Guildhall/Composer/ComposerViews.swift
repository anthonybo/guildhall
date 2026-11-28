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
				.font(.title3)
				.frame(width: 44, height: 44)
				.contentShape(Rectangle())
		}
		.buttonStyle(.borderless)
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
				HStack(spacing: 10) {
					ForEach(composer.attachments) { chip in
						AttachmentChip(chip: chip) { composer.remove(chip.id) }
					}
				}
				// Room inside the scroll view for each chip's remove badge, which sits
				// over its corner as in Messages and would otherwise be clipped.
				.padding(.horizontal, 16)
				.padding(.top, 14)
				.padding(.bottom, 4)
			}
			.accessibilityIdentifier("composer-attachments")
		}
	}
}

/// A thumbnail with a remove badge on its corner, as Messages shows a picture about
/// to be sent; one that failed says why beside it.
private struct AttachmentChip: View {
	let chip: ComposerModel.Attachment
	let remove: () -> Void

	var body: some View {
		HStack(spacing: 10) {
			preview
				.frame(width: 56, height: 56)
				.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
			if case .failed(let why) = chip.state {
				Text(why)
					.font(.footnote)
					.foregroundStyle(.red)
					.lineLimit(2)
					.frame(maxWidth: 200, alignment: .leading)
					.padding(.trailing, 14)
			}
		}
		.background {
			if case .failed = chip.state {
				RoundedRectangle(cornerRadius: 12, style: .continuous)
					.fill(Color(uiColor: .secondarySystemBackground))
			}
		}
		.overlay(alignment: .topTrailing) {
			Button(action: remove) {
				// A cross in the background color on a disc in the text color: it stands
				// out over any photo, light or dark, in either mode.
				Image(systemName: "xmark.circle.fill")
					.symbolRenderingMode(.palette)
					.foregroundStyle(Color(uiColor: .systemBackground), Color(uiColor: .label).opacity(0.75))
					.font(.title3)
					.frame(width: 44, height: 44)
					.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.offset(x: 14, y: -14)
			.accessibilityLabel(removeLabel)
			.accessibilityIdentifier("composer-remove-attachment")
		}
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

