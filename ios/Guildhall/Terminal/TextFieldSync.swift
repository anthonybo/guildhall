import UIKit

/// The text view behind the message box, which SwiftUI does not hand out.
@MainActor
enum TextFieldSync {
	/// After the message box is emptied, make the field on screen agree.
	///
	/// On the phone it went on showing a sent message while the app's text was already empty
	/// (Send gray, no clear button; B-44), so emptying the app's text again, which is what
	/// B-25 did, changed nothing. Looked at a few times, since iOS can hand text back late;
	/// each look stops at once if anything has been typed. `gone` is what was in the box:
	/// only that is removed, never something new the app has yet to hear about.
	static func emptied(of gone: String, isEmpty: @escaping @MainActor () -> Bool) async {
		for wait in [0, 100, 300, 600, 1000] {
			try? await Task.sleep(for: .milliseconds(wait))
			guard !Task.isCancelled, isEmpty() else { return }
			if let field = focused(), let shown = field.text, isLeftover(shown, of: gone) { field.text = "" }
		}
	}

	/// The same message, or the same but for a last word autocorrect changed on the way out.
	nonisolated static func isLeftover(_ shown: String, of gone: String) -> Bool {
		func start(_ s: String) -> Substring {
			let line = s.trimmingCharacters(in: .whitespacesAndNewlines)
			return line.lastIndex(of: " ").map { line[..<$0] } ?? ""
		}
		let a = shown.trimmingCharacters(in: .whitespacesAndNewlines), b = gone.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !a.isEmpty else { return false }
		return a == b || (!start(a).isEmpty && start(a) == start(b))
	}

	static func focused() -> UITextView? {
		FirstResponder.found = nil
		UIApplication.shared.sendAction(#selector(UIResponder.guildhallReportFirstResponder), to: nil, from: nil, for: nil)
		return FirstResponder.found as? UITextView
	}
}

@MainActor
private enum FirstResponder {
	static weak var found: UIResponder?
}

extension UIResponder {
	/// Sent to nobody in particular, UIKit delivers it to whatever has the keyboard.
	@objc fileprivate func guildhallReportFirstResponder() { FirstResponder.found = self }
}
