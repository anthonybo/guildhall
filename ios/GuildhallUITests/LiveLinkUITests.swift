import XCTest

/// A link on a real session's screen opens when tapped, and can be copied from the menu.
/// Against the same throwaway server and scratch session as `LiveTerminalUITests`; the
/// scratch Claude is started with a prompt that prints `GUILDHALL_E2E_LINK`. Taps, never
/// types: nothing reaches the session.
@MainActor
final class LiveLinkUITests: XCTestCase {
	func testALinkOnTheScreenOpensAndCopies() throws {
		let env = ProcessInfo.processInfo.environment
		guard let url = env["GUILDHALL_E2E_URL"], let code = env["GUILDHALL_E2E_PASSCODE"],
		      let control = env["GUILDHALL_E2E_CONTROL"], let link = env["GUILDHALL_E2E_LINK"] else {
			throw XCTSkip("needs a throwaway server and a scratch session showing a link")
		}
		continueAfterFailure = false
		let app = XCUIApplication()
		app.launchArguments = ["-ui-testing"]
		app.launch()

		app.buttons["settings"].tap()
		let address = app.textFields["address"]
		XCTAssertTrue(address.waitForExistence(timeout: 5))
		address.tap()
		address.typeText(url)
		app.secureTextFields["passcode"].tap()
		app.secureTextFields["passcode"].typeText(code)
		app.secureTextFields["control-password"].tap()
		app.secureTextFields["control-password"].typeText(control)
		app.buttons["test-connection"].tap()
		XCTAssertTrue(app.staticTexts["test-result"].waitForExistence(timeout: 15))
		app.navigationBars.buttons.element(boundBy: 0).tap()

		let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'session-row' AND label CONTAINS[c] 'test-only-ios-term'")).firstMatch
		XCTAssertTrue(row.waitForExistence(timeout: 20), "the scratch session is not in the list")
		row.tap()
		let grid = app.descendants(matching: .any)["terminal-grid"]
		XCTAssertTrue(grid.waitForExistence(timeout: 15), "the terminal did not open")

		// The screen's menu lists it, under Links, by host and path.
		let label = link.replacingOccurrences(of: "https://", with: "")
		app.buttons["terminal-more"].firstMatch.tap()
		let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
		XCTAssertTrue(item.waitForExistence(timeout: 10), "the menu does not list the link")
		attach(app, "menu")
		item.tap()
		let copy = app.buttons["Copy Link"]
		XCTAssertTrue(copy.waitForExistence(timeout: 5))
		copy.tap()
		// Not read back: the runner reading the clipboard raises iOS's "would like to paste
		// from Guildhall" prompt, which no test tap can answer, and the run hung on it (seen).

		// The drawn link itself: a tap opens it in Safari.
		let drawn = grid.links.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
		XCTAssertTrue(drawn.waitForExistence(timeout: 10), "the link on the screen is not a link")
		attach(app, "screen with the link")
		drawn.tap()
		let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
		XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15), "tapping the link did not open Safari")
		attach(safari, "safari")
	}

	private func attach(_ app: XCUIApplication, _ name: String) {
		let shot = XCTAttachment(screenshot: app.screenshot())
		shot.name = name
		shot.lifetime = .keepAlways
		add(shot)
	}
}
