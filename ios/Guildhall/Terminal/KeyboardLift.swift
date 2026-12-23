import SwiftUI

/// How much of the screen the keyboard covers, from iOS's own announcements.
///
/// SwiftUI keeps this for each screen, and loses track of a screen that is covered while
/// the phone turns: back from History the message box was under the keyboard, or was left
/// 208 pt up, the height of a sideways keyboard, with no keyboard at all (B-43).
/// This listens for the whole app, covered or not, and "hidden" always means zero.
@MainActor
@Observable
final class KeyboardSpace {
	static let shared = KeyboardSpace()

	private(set) var covered: CGFloat = 0
	@ObservationIgnored private var tokens: [any NSObjectProtocol] = []

	init(center: NotificationCenter = .default) {
		for name in [UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillChangeFrameNotification] {
			listen(center, name) { note in
				guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return nil }
				let screen = (note.object as? UIScreen)?.bounds ?? MainActor.assumeIsolated { UIScreen.main.bounds }
				return KeyboardSpace.covered(by: end, of: screen)
			}
		}
		for name in [UIResponder.keyboardWillHideNotification, UIResponder.keyboardDidHideNotification] {
			listen(center, name) { _ in 0 }
		}
		UIDevice.current.beginGeneratingDeviceOrientationNotifications()
		tokens.append(center.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated { self?.turning() }
		})
	}

	/// An open menu hides the keyboard but leaves the text box selected. Turning the phone
	/// then made iOS load the keyboard again in the middle of the turn, which crashed the app
	/// inside SwiftUI (AttributeGraph; B-45). So the box is let go before the turn.
	private func turning() {
		guard covered == 0, UIDevice.current.orientation.isValidInterfaceOrientation else { return }
		Self.letGo()
	}

	/// Put the keyboard away for good, whatever has it, so iOS does not bring it back.
	static func letGo() {
		for scene in UIApplication.shared.connectedScenes {
			for window in (scene as? UIWindowScene)?.windows ?? [] { window.endEditing(true) }
		}
	}

	/// The keyboard's height over the bottom of the screen; 0 for one that is off it, or for
	/// the empty frame iOS reports with "Prefer Cross-Fade Transitions" on; nil for a frame
	/// that says nothing about this screen.
	///
	/// That last one is the gap itself. Typing sideways, then home, then upright, then back:
	/// the last thing iOS announced was the sideways keyboard, 956 wide and 208 high, on a
	/// screen 440 wide. It comes as "did show", which is not listened to for that reason, and
	/// anything as wrong as that is ignored whatever it comes as.
	nonisolated static func covered(by keyboard: CGRect, of screen: CGRect) -> CGFloat? {
		if keyboard.width > 0, abs(keyboard.width - screen.width) > 40 { return nil }
		guard keyboard.height > 0, keyboard.width > 0, keyboard.maxY >= screen.maxY - 1 else { return 0 }
		return max(0, screen.maxY - max(keyboard.minY, screen.minY))
	}

	private func listen(_ center: NotificationCenter, _ name: Notification.Name, _ read: @escaping @Sendable (Notification) -> CGFloat?) {
		tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
			guard let now = read(note) else { return }
			let seconds = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0
			MainActor.assumeIsolated {
				guard let self else { return }
				guard self.covered != now else { return }
				// The keyboard's own curve, near enough that the box rides on it.
				withAnimation(seconds > 0 ? .smooth(duration: seconds) : nil) { self.covered = now }
			}
		})
	}
}

/// Keeps a screen's bottom on top of the keyboard, in place of SwiftUI's own avoidance.
struct KeyboardLift: ViewModifier {
	/// The home indicator's room, which the screen already keeps and the keyboard covers.
	@State private var home: CGFloat = 0

	func body(content: Content) -> some View {
		content
			.padding(.bottom, max(0, KeyboardSpace.shared.covered - home))
			.onGeometryChange(for: CGSize.self, of: \.size) { _ in home = Self.homeRoom() }
			.ignoresSafeArea(.keyboard, edges: .bottom)
			.onAppear { home = Self.homeRoom() }
	}

	/// The window's, which never includes a keyboard.
	private static func homeRoom() -> CGFloat {
		UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets.bottom ?? 0
	}
}
