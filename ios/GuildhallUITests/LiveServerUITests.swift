import XCTest

/// The app against a real guildhall server: the throwaway demo one `tools/e2e.sh` starts
/// on 127.0.0.1 with a passcode made for the run. Skipped unless that script set it up,
/// so `tools/test.sh` never reaches for a server.
@MainActor
final class LiveServerUITests: XCTestCase {
	func testSignsInAndShowsTheLiveSessions() throws {
		let env = ProcessInfo.processInfo.environment
		guard let url = env["GUILDHALL_E2E_URL"], let code = env["GUILDHALL_E2E_PASSCODE"] else {
			throw XCTSkip("run through ios/tools/e2e.sh")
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
		let passcode = app.secureTextFields["passcode"]
		passcode.tap()
		passcode.typeText(code)
		// A secure field shows one dot per character; anything short means the typing
		// was lost on the way in, which is a different failure from a refused passcode.
		let typed = XCTAttachment(screenshot: app.screenshot())
		typed.name = "after typing the passcode"
		typed.lifetime = .keepAlways
		add(typed)
		let dots = (passcode.value as? String)?.count ?? -1
		XCTAssertEqual(dots, code.count, "the passcode field holds \(dots) characters after typing \(code.count)")

		// The whole sign-in: POST /auth with the passcode, then a read with the Bearer.
		app.buttons["test-connection"].tap()
		let result = app.staticTexts["test-result"]
		XCTAssertTrue(result.waitForExistence(timeout: 15))
		XCTAssertFalse(result.label.localizedCaseInsensitiveContains("not accepted"), result.label)
		XCTAssertFalse(result.label.localizedCaseInsensitiveContains("refused"), result.label)

		// Back to the list, which the event stream fills. The demo office has ten.
		app.navigationBars.buttons.element(boundBy: 0).tap()
		let rows = app.descendants(matching: .any).matching(identifier: "session-row")
		XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20), "no sessions arrived")
		XCTAssertTrue(app.staticTexts["lanternfish"].exists || app.buttons.containing(NSPredicate(format: "label CONTAINS 'lanternfish'")).firstMatch.exists,
		              "a known demo session is not in the list")
		XCTAssertFalse(app.descendants(matching: .any)["feed-banner"].exists, "the list says it is disconnected")

		let shot = XCTAttachment(screenshot: app.screenshot())
		shot.name = "live session list"
		shot.lifetime = .keepAlways
		add(shot)
	}
}
