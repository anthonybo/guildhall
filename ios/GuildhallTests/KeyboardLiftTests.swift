import Testing
import UIKit
@testable import Guildhall

@MainActor
struct KeyboardLiftTests {
	private let upright = CGRect(x: 0, y: 0, width: 430, height: 932)

	@Test func coversOnlyWhatIsOnTheScreen() {
		#expect(KeyboardSpace.covered(by: CGRect(x: 0, y: 586, width: 430, height: 346), of: upright) == 346)
		#expect(KeyboardSpace.covered(by: CGRect(x: 0, y: 932, width: 430, height: 346), of: upright) == 0)
		#expect(KeyboardSpace.covered(by: .zero, of: upright) == 0)
	}

	/// As announced last, after the upright one, on coming back upright (measured 2026-12-23).
	@Test func aSidewaysKeyboardOnAnUprightScreenIsIgnored() {
		let screen = CGRect(x: 0, y: 0, width: 440, height: 956)
		#expect(KeyboardSpace.covered(by: CGRect(x: 0, y: 232, width: 956, height: 208), of: screen) == nil)
		#expect(KeyboardSpace.covered(by: CGRect(x: 0, y: 613, width: 449, height: 343), of: screen) == 343)
	}

	/// The gap on the phone: a sideways keyboard's height kept after it had gone.
	@Test func hiddenIsAlwaysZero() {
		let center = NotificationCenter()
		let space = KeyboardSpace(center: center)
		let screen = UIScreen.main.bounds
		let frame = CGRect(x: 0, y: screen.maxY - 208, width: screen.width, height: 208)
		center.post(name: UIResponder.keyboardWillShowNotification, object: nil, userInfo: [UIResponder.keyboardFrameEndUserInfoKey: frame])
		#expect(space.covered == 208)
		center.post(name: UIResponder.keyboardWillHideNotification, object: nil, userInfo: [UIResponder.keyboardFrameEndUserInfoKey: frame])
		#expect(space.covered == 0)
	}

	@Test func onlyTheSentMessageIsTakenOut() {
		#expect(TextFieldSync.isLeftover("run the test again", of: "run the test again"))
		#expect(TextFieldSync.isLeftover("run the test again", of: "run the test agian"))
		#expect(!TextFieldSync.isLeftover("", of: "run the test again"))
		#expect(!TextFieldSync.isLeftover("n", of: "run the test again"))
		#expect(!TextFieldSync.isLeftover("next", of: "yes"))
	}
}
