import SwiftUI
import UIKit

/// The screen as plain text, to select from or copy whole.
///
/// The drawn grid cannot be selected across lines: each row is its own `Text`, and
/// SwiftUI's text selection on iOS copies one of them at a time. A read-only
/// `UITextView` gives the system's own selection — handles, magnifier, Select All,
/// Share — which is what anyone who has copied text on an iPhone expects.
///
/// A snapshot, taken when the sheet opens: the poll keeps redrawing the screen
/// behind it, and a selection that moved under the person's thumb could not be made.
struct TerminalTextSheet: View {
	let text: String
	@Environment(\.dismiss) private var dismiss
	@State private var copied = 0

	var body: some View {
		NavigationStack {
			Group {
				if text.isEmpty {
					ContentUnavailableView("Nothing on the screen", systemImage: "text.alignleft")
				} else {
					SelectableText(text: text)
						.ignoresSafeArea(edges: .bottom)
				}
			}
			.navigationTitle("Screen Text")
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Copy All", systemImage: "doc.on.doc") {
						UIPasteboard.general.string = text
						copied += 1
					}
					.labelStyle(.titleOnly)
					.disabled(text.isEmpty)
					.accessibilityIdentifier("terminal-copy-all")
				}
				ToolbarItem(placement: .confirmationAction) {
					Button("Done") { dismiss() }
						.accessibilityIdentifier("terminal-text-done")
				}
			}
			.sensoryFeedback(.success, trigger: copied)
		}
	}
}

/// What the sheet shows: a fresh identity per opening, so opening it twice on an
/// unchanged screen still presents.
struct ScreenSnapshot: Identifiable {
	let id = UUID()
	let text: String
}

/// A read-only, selectable `UITextView` in the terminal's monospaced face, at the
/// person's text size, opened scrolled to the end — where the latest output is.
struct SelectableText: UIViewRepresentable {
	let text: String

	func makeUIView(context: Context) -> BottomTextView {
		let view = BottomTextView()
		view.isEditable = false
		view.isSelectable = true
		view.alwaysBounceVertical = true
		view.backgroundColor = .systemBackground
		view.textColor = .label
		view.adjustsFontForContentSizeCategory = true
		view.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
		view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 24, right: 12)
		// Links only: a tap opens one, a long press offers Copy Link. Phone numbers and
		// dates in a terminal are mostly ports, hashes and timestamps.
		view.dataDetectorTypes = .link
		view.accessibilityIdentifier = "terminal-text"
		view.text = text
		return view
	}

	func updateUIView(_ view: BottomTextView, context: Context) {
		if view.text != text { view.text = text }
	}
}

/// Scrolls to the end once, at its first layout with a real size: before that the
/// content height is not known and the offset would be wrong.
final class BottomTextView: UITextView {
	private var placed = false

	override func layoutSubviews() {
		super.layoutSubviews()
		guard !placed, bounds.height > 0 else { return }
		placed = true
		let bottom = contentSize.height + adjustedContentInset.bottom - bounds.height
		setContentOffset(CGPoint(x: 0, y: max(-adjustedContentInset.top, bottom)), animated: false)
	}
}
