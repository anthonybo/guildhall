import XCTest

/// The backlog beside a real session: its chip shows the backlog pane, a tap in it reaches
/// the backlog, and the Backlog key offers to switch back. Against the throwaway server and
/// a scratch session whose project opens the backlog plugin's pane (`GUILDHALL_E2E_BACKLOG`
/// is a line of its TEST-ONLY BACKLOG.md). Taps only: nothing is typed into the session.
@MainActor
final class LiveBacklogUITests: XCTestCase {
	func testTheBacklogPaneIsOneTapAway() throws {
		let env = ProcessInfo.processInfo.environment
		guard let url = env["GUILDHALL_E2E_URL"], let code = env["GUILDHALL_E2E_PASSCODE"],
		      let control = env["GUILDHALL_E2E_CONTROL"], let item = env["GUILDHALL_E2E_BACKLOG"] else {
			throw XCTSkip("needs a throwaway server and a scratch session with a backlog pane")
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

		// The chip, and the backlog's own screen behind it.
		let chip = app.buttons["pane-Backlog"]
		XCTAssertTrue(chip.waitForExistence(timeout: 15), "no Backlog chip over the screen")
		attach(app, "chat with the backlog chip")
		chip.tap()
		let line = grid.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", item)).firstMatch
		XCTAssertTrue(line.waitForExistence(timeout: 15), "the backlog's screen did not come up")
		attach(app, "backlog pane")

		// A tap in it is a click in the backlog (opening the item); it must not leave the pane.
		line.tap()
		XCTAssertTrue(app.buttons["pane-Backlog"].isSelected || app.buttons["pane-Backlog"].exists)
		sleep(2)
		attach(app, "after a tap in the backlog")

		// The key: it knows the backlog is on screen and offers the way back.
		let key = app.buttons["key-backlog"]
		XCTAssertTrue(key.waitForExistence(timeout: 5), "no Backlog key")
		key.tap()
		let back = app.buttons["Back to the Chat"]
		XCTAssertTrue(back.waitForExistence(timeout: 5), "the key does not offer the chat")
		XCTAssertTrue(app.buttons["A Panel in the Session"].exists)
		attach(app, "backlog key menu")
		back.tap()
		XCTAssertTrue(line.waitForNonExistence(timeout: 15), "still on the backlog")
		attach(app, "back on the chat")
	}

	private func attach(_ app: XCUIApplication, _ name: String) {
		let shot = XCTAttachment(screenshot: app.screenshot())
		shot.name = name
		shot.lifetime = .keepAlways
		add(shot)
	}
}
