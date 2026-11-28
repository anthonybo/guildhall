import SwiftUI
import UIKit

/// A message you typed, as a bubble on the trailing side — the conversation shape every
/// iPhone user already reads without thinking. Pink, `Theme.you`, because nothing else in
/// the history is yours: three of them in ninety-four entries are the only way to find
/// your place (`web/transcript.ts:75-82`).
struct YouBubble: View {
	let text: String
	let date: Date?
	let queued: Bool
	@Binding var selecting: SelectedText?

	var body: some View {
		VStack(alignment: .trailing, spacing: 4) {
			Text(text)
				.padding(.horizontal, 14)
				.padding(.vertical, 9)
				// A wash of the color rather than the solid: white on the dark-mode pink is
				// under 3:1, and primary text on a 15% wash reads in both modes.
				.background(Theme.you.opacity(0.16), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
				.copyMenu(plain: text, codes: [], selecting: $selecting)
			// When, on your messages only: against a landmark, "3 hr. ago" is what turns a
			// wall of conversation into somewhere you can navigate. On every reply it would
			// be noise — they are all within a minute of the message above them.
			if date != nil || queued {
				HStack(spacing: 4) {
					if queued { Text("Sent while Claude was working ·") }
					if let date { Text(date, format: .relative(presentation: .named)) }
				}
				.font(.caption2)
				.foregroundStyle(.secondary)
				.padding(.horizontal, 6)
			}
		}
		// Not the full width: a bubble that reaches the leading edge stops reading as
		// "mine" and starts reading as another card.
		.padding(.leading, 48)
		.frame(maxWidth: .infinity, alignment: .trailing)
		.padding(.top, 12)
		.accessibilityElement(children: .combine)
		.accessibilityLabel(spoken)
	}

	private var spoken: String {
		var parts = ["You", text]
		if queued { parts.append("sent while Claude was working") }
		if let date { parts.append(date.formatted(.relative(presentation: .named))) }
		return parts.joined(separator: ", ")
	}
}

/// Text picked for the Select Text sheet.
struct SelectedText: Identifiable {
	let id = UUID()
	let text: String
}

extension View {
	/// Copy on a long press, the way Messages offers it: the whole message as plain text,
	/// each code block on its own, and Select Text for copying part of one.
	///
	/// A menu rather than `.textSelection(.enabled)`: on iOS that only ever offers to copy
	/// one whole `Text`, so a reply drawn as several blocks could be copied a paragraph at
	/// a time and never as a whole, and a context menu on the same view takes the long
	/// press away from it anyway.
	func copyMenu(plain: String, codes: [String], selecting: Binding<SelectedText?>) -> some View {
		contextMenu {
			Button {
				UIPasteboard.general.string = plain
			} label: {
				Label("Copy", systemImage: "doc.on.doc")
			}
			ForEach(Array(codes.enumerated()), id: \.offset) { index, code in
				Button {
					UIPasteboard.general.string = code
				} label: {
					Label(codes.count == 1 ? "Copy Code" : "Copy Code \(index + 1)", systemImage: "chevron.left.forwardslash.chevron.right")
				}
			}
			Button {
				selecting.wrappedValue = SelectedText(text: plain)
			} label: {
				Label("Select Text", systemImage: "selection.pin.in.out")
			}
			LinkMenuItems(urls: Links.urls(plain))
		}
	}
}

/// A message in a sheet where any part of it can be selected, with the system's own
/// handles, loupe and menu — what SwiftUI's `Text` cannot do on iOS.
struct SelectTextSheet: View {
	let text: String
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			SelectableTextView(text: text)
				.ignoresSafeArea(edges: .bottom)
				.navigationTitle("Select Text")
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .confirmationAction) {
						Button("Done") { dismiss() }
					}
				}
		}
		.presentationDetents([.medium, .large])
		// Opaque: at the medium detent the default sheet let the history show through
		// behind the text being selected (seen in the simulator).
		.presentationBackground(Color(.systemBackground))
	}
}

private struct SelectableTextView: UIViewRepresentable {
	let text: String

	func makeUIView(context: Context) -> UITextView {
		let view = UITextView()
		view.isEditable = false
		view.isSelectable = true
		view.font = .preferredFont(forTextStyle: .body)
		view.adjustsFontForContentSizeCategory = true
		view.textColor = .label
		view.backgroundColor = .systemBackground
		view.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 32, right: 12)
		view.accessibilityIdentifier = "select-text"
		// A tap on a link opens it, a long press offers Copy Link, as in Notes.
		view.dataDetectorTypes = .link
		return view
	}

	func updateUIView(_ view: UITextView, context: Context) {
		if view.text != text { view.text = text }
	}
}
