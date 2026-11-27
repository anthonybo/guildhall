import XCTest

/// The terminal against a real guildhall and a real, throwaway Claude session: one started
/// in a scratch cmux workspace for the run, never anyone's working session. Skipped unless
/// all three values are handed in (`TEST_RUNNER_`-prefixed on the xcodebuild line), so
/// `tools/test.sh` never reaches for a server or a session. The session is found by its
/// scratch folder's name, `TEST-ONLY-ios-term`, and nothing else in the list is touched.
///
/// What it proves that the stubbed tests cannot: the screen as cmux really draws it decodes
/// and shows, a key reaches the pane, and a message typed here arrives and is answered.
@MainActor
final class LiveTerminalUITests: XCTestCase {
	func testReadsTypesAndSendsToAScratchSession() throws {
		let env = ProcessInfo.processInfo.environment
		guard let url = env["GUILDHALL_E2E_URL"], let code = env["GUILDHALL_E2E_PASSCODE"],
		      let control = env["GUILDHALL_E2E_CONTROL"] else {
			throw XCTSkip("needs a throwaway server and a scratch session")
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
		XCTAssertEqual((app.secureTextFields["control-password"].value as? String)?.count, control.count,
		               "the control password field lost characters on the way in")
		app.buttons["test-connection"].tap()
		XCTAssertTrue(app.staticTexts["test-result"].waitForExistence(timeout: 15))

		// The scratch session's row, by its folder name. The server lists every session on
		// the Mac, so the row is picked by that name and nothing else is ever tapped.
		app.navigationBars.buttons.element(boundBy: 0).tap()
		let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'session-row' AND label CONTAINS[c] 'test-only-ios-term'")).firstMatch
		XCTAssertTrue(row.waitForExistence(timeout: 20), "the scratch session is not in the list")
		row.tap()
		let grid = app.descendants(matching: .any)["terminal-grid"]
		XCTAssertTrue(grid.waitForExistence(timeout: 15), "the terminal did not open")
		// Claude's prompt box is drawn with a "?" shortcuts hint or a ">" prompt; any drawn
		// row proves the real grid decoded.
		let anyRow = grid.staticTexts.element(boundBy: 0)
		XCTAssertTrue(anyRow.waitForExistence(timeout: 15), "nothing was drawn")
		XCTAssertFalse(app.descendants(matching: .any)["terminal-stopped"].exists, "the poll stopped")
		attach(app, "screen as read")

		// A harmless key: Escape at an idle prompt does nothing.
		app.buttons["key-escape"].tap()
		XCTAssertFalse(app.descendants(matching: .any)["terminal-stopped"].waitForExistence(timeout: 2),
		               "a key was refused")

		let composer = app.descendants(matching: .any)["terminal-composer"]
		composer.tap()
		composer.typeText("Reply with only the word TESTPONG and nothing else")
		app.buttons["terminal-send"].tap()
		let answer = grid.staticTexts.containing(NSPredicate(format: "label CONTAINS 'TESTPONG'"))
		XCTAssertTrue(answer.firstMatch.waitForExistence(timeout: 60), "the message was not shown as sent or answered")
		// Twice on screen: the message as typed, and the reply.
		let seen = Date()
		while answer.count < 2 && Date().timeIntervalSince(seen) < 90 { RunLoop.current.run(until: Date() + 1) }
		attach(app, "after the reply")
		XCTAssertGreaterThanOrEqual(answer.count, 2, "the message arrived but no reply was drawn")

		// The same conversation as history: the message and its answer, read from the transcript.
		app.buttons["history"].tap()
		let written = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'TESTPONG'"))
		XCTAssertTrue(written.firstMatch.waitForExistence(timeout: 20), "the history does not show the message")
		attach(app, "history")
		app.navigationBars.buttons.element(boundBy: 0).tap()
		app.navigationBars.buttons.element(boundBy: 0).tap()

		// The new-session panel lists what the Mac offers. Looked at only: nothing is tapped
		// in it, so nothing is started.
		app.buttons["new-session"].tap()
		XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] 'projects'")).firstMatch.waitForExistence(timeout: 20), "the new-session panel did not load its projects")
		attach(app, "new session")
		app.swipeDown(velocity: .fast)

		// Not tested here: opening the session by `guildhall://` link. XCUIApplication.open
		// relaunches the app, which throws away the test-only settings typed above
		// (measured: the address field read empty afterwards), so it cannot say anything
		// about a link reaching a signed-in app. DeepLink and AppRouter are unit-tested.
	}

	private func attach(_ app: XCUIApplication, _ name: String) {
		let shot = XCTAttachment(screenshot: app.screenshot())
		shot.name = name
		shot.lifetime = .keepAlways
		add(shot)
	}
}
