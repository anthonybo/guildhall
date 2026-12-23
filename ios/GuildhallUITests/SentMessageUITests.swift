import XCTest

/// A sent message leaves the box. On the phone it stayed on screen after it had arrived,
/// with Send gray and no clear button: the app's text was empty and the field still showed
/// the old one (B-44). Runs on the fixture terminal, so nothing is sent anywhere.
@MainActor
final class SentMessageUITests: XCTestCase {
	private var app: XCUIApplication!
	private var composer: XCUIElement { app.descendants(matching: .any)["terminal-composer"] }
	private static let placeholder = "Type into this session…"

	override func setUp() async throws {
		continueAfterFailure = true
		XCUIDevice.shared.orientation = .portrait
		app = XCUIApplication()
		app.launchArguments = ["-ui-testing"]
		app.launchEnvironment["GUILDHALL_UI_COMPUTERS"] = #"[{"name":"Test","address":"http://127.0.0.1:9","passcode":"TEST-ONLY-code","control":"TEST-ONLY-control"}]"#
		app.launchEnvironment["GUILDHALL_UI_LINK"] = "guildhall://session/00000000-0000-4000-8000-000000000001"
		app.launchEnvironment["GUILDHALL_UI_FAKE_TERMINAL"] = "1"
		if name.contains("HandedBack") { app.launchEnvironment["GUILDHALL_UI_HAND_BACK"] = "1" }
		app.launch()
		XCTAssertTrue(composer.waitForExistence(timeout: 20), "the fixture terminal did not open")
		composer.tap()
		XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "no keyboard")
		let intro = app.buttons["Continue"]
		if intro.exists { intro.tap() }
	}

	func testReturnSends() { each { app.keyboards.buttons.matching(NSPredicate(format: "label ==[c] 'send' OR label ==[c] 'return'")).firstMatch.tap() } }
	/// iOS puts the old text back in the field without telling the app.
	func testHandedBack() { each(["again", "tset"]) { app.buttons["terminal-send"].tap() } }
	func testArrowSends() { each { app.buttons["terminal-send"].tap() } }

	/// Last words the keyboard wants to change, is unsure of, or is happy with.
	private func each(_ words: [String] = ["tset", "teh", "agian", "again", "dont"], _ send: () -> Void) {
		for (i, last) in words.enumerated() {
			composer.typeText("run the test ")
			for letter in last { app.keys.matching(NSPredicate(format: "label ==[c] %@", String(letter))).firstMatch.tap() }
			let typed = composer.value as? String ?? ""
			send()
			sleep(3)
			let shown = composer.value as? String ?? ""
			print("SENTBOX \(i) \(last): typed '\(typed)' now '\(shown)' send enabled \(app.buttons["terminal-send"].isEnabled)")
			XCTAssertTrue(shown.isEmpty || shown == Self.placeholder, "'\(last)': the sent message is still in the box: '\(shown)'")
			if !(shown.isEmpty || shown == Self.placeholder) {
				let shot = XCTAttachment(screenshot: app.screenshot())
				shot.name = last
				shot.lifetime = .keepAlways
				add(shot)
				composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: shown.count + 2))
			}
		}
	}
}
