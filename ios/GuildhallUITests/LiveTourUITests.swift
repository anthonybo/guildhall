import XCTest

/// Screenshots of every screen against a real server, for looking at rather than asserting:
/// the list, the terminal with the keyboard up, the slash menu, history, the new-session
/// panel and Settings. Run by `tools/test.sh tour` with the same throwaway server and
/// scratch session as `LiveTerminalUITests`; it types into the message box but never sends.
@MainActor
final class LiveTourUITests: XCTestCase {
	func testTour() throws {
		let env = ProcessInfo.processInfo.environment
		guard let url = env["GUILDHALL_E2E_URL"], let code = env["GUILDHALL_E2E_PASSCODE"],
		      let control = env["GUILDHALL_E2E_CONTROL"] else {
			throw XCTSkip("needs a throwaway server and a scratch session")
		}
		let app = XCUIApplication()
		app.launchArguments = ["-ui-testing"]
		app.launch()
		shot(app, "01 empty list")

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
		_ = app.staticTexts["test-result"].waitForExistence(timeout: 15)
		shot(app, "02 settings")

		app.navigationBars.buttons.element(boundBy: 0).tap()
		let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'session-row' AND label CONTAINS[c] 'test-only-ios-term'")).firstMatch
		XCTAssertTrue(row.waitForExistence(timeout: 20))
		shot(app, "03 list")

		// The same sessions as the office, then back to the list. Nothing in the room is
		// tapped: the tour opens the scratch session from the list below.
		app.segmentedControls["home-layout"].buttons["Office"].tap()
		let desk = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'office-desk' AND label CONTAINS[c] 'test-only-ios-term'")).firstMatch
		XCTAssertTrue(desk.waitForExistence(timeout: 10))
		RunLoop.current.run(until: Date() + 1)
		shot(app, "03b office")
		app.segmentedControls["home-layout"].buttons["List"].tap()
		XCTAssertTrue(row.waitForExistence(timeout: 10))

		row.tap()
		let grid = app.descendants(matching: .any)["terminal-grid"]
		XCTAssertTrue(grid.waitForExistence(timeout: 15))
		RunLoop.current.run(until: Date() + 3)
		shot(app, "04 terminal")

		// The screen's menu, and the screen as selectable text; closed with Done.
		app.buttons["terminal-more"].tap()
		RunLoop.current.run(until: Date() + 1)
		shot(app, "04b terminal menu")
		app.buttons["Select Text"].tap()
		RunLoop.current.run(until: Date() + 2)
		shot(app, "04c screen text")
		app.buttons["terminal-text-done"].tap()
		RunLoop.current.run(until: Date() + 1)

		let composer = app.descendants(matching: .any)["terminal-composer"]
		composer.tap()
		RunLoop.current.run(until: Date() + 1)
		shot(app, "05 keyboard up")
		composer.typeText("/")
		RunLoop.current.run(until: Date() + 4)
		shot(app, "06 slash")
		composer.typeText("imp")
		RunLoop.current.run(until: Date() + 2)
		shot(app, "07 slash filtered")
		// Empty the box again so nothing typed here can be sent by a later tap.
		composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))

		// The field growing with a long message, emptied with the clear button, never sent.
		composer.typeText("This is a long message that should wrap over several lines so the box grows the way the one in Messages does, then stops growing and scrolls")
		RunLoop.current.run(until: Date() + 1)
		shot(app, "07b long message")
		app.buttons["terminal-clear"].tap()

		// The full list behind the slash button, then searched, then a row picked: that
		// only types "/review " into the box, which is cleared again unsent. (Picking is
		// also the way out: iOS hides the sheet's Cancel while its search is active.)
		app.buttons["slash-button"].tap()
		RunLoop.current.run(until: Date() + 4)
		shot(app, "07c slash sheet")
		app.searchFields.firstMatch.tap()
		app.searchFields.firstMatch.typeText("review")
		RunLoop.current.run(until: Date() + 1)
		shot(app, "07d slash sheet search")
		app.buttons["slash-sheet-review"].firstMatch.tap()
		RunLoop.current.run(until: Date() + 2)
		shot(app, "07e slash picked")
		app.buttons["terminal-clear"].tap()

		app.buttons["history"].tap()
		RunLoop.current.run(until: Date() + 4)
		shot(app, "08 history")
		// The copy menu and the Select Text sheet. Copy itself is never tapped: it would
		// overwrite whatever is on the simulator's pasteboard.
		let reply = app.descendants(matching: .any).matching(identifier: "history-reply").firstMatch
		if reply.waitForExistence(timeout: 5) {
			reply.press(forDuration: 1.2)
			XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 5), "no Copy in the reply's menu")
			shot(app, "08b history menu")
			app.buttons["Select Text"].tap()
			XCTAssertTrue(app.textViews["select-text"].waitForExistence(timeout: 5))
			RunLoop.current.run(until: Date() + 1)
			shot(app, "08c select text")
			app.buttons["Done"].tap()
			RunLoop.current.run(until: Date() + 1)
		}
		app.navigationBars.buttons.element(boundBy: 0).tap()
		app.navigationBars.buttons.element(boundBy: 0).tap()

		app.buttons["new-session"].tap()
		RunLoop.current.run(until: Date() + 4)
		shot(app, "09 new session")
	}

	private func shot(_ app: XCUIApplication, _ name: String) {
		let a = XCTAttachment(screenshot: app.screenshot())
		a.name = name
		a.lifetime = .keepAlways
		add(a)
	}
}
