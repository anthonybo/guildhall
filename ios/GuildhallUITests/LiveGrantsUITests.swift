import XCTest

/// Approving a control request against a real, throwaway server with control on and one
/// request waiting (`guildhall --on 127.0.0.1:<port> request` from a second scratch config).
/// Opened from Settings, right after the credentials are typed. Skipped without that setup,
/// so `tools/test.sh` never reaches for a server. Approves only what the test was told
/// the code would be, so it cannot approve a request someone else made.
@MainActor
final class LiveGrantsUITests: XCTestCase {
	func testApprovesARequestFromTheLink() throws {
		let env = ProcessInfo.processInfo.environment
		guard let url = env["GUILDHALL_E2E_URL"], let code = env["GUILDHALL_E2E_PASSCODE"],
		      let control = env["GUILDHALL_E2E_CONTROL"], let grantCode = env["GUILDHALL_E2E_GRANT_CODE"] else {
			throw XCTSkip("needs a throwaway server with a control request waiting")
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
		// From Settings, straight after typing the password: the screen must use what was
		// just typed. (Not `app.open(guildhall://grants)`: XCUITest relaunches the app for it,
		// and a `-ui-testing` launch wipes the settings typed above. DeepLinkTests has the link.)
		app.buttons["control-requests"].tap()
		let shown = app.staticTexts["grant-code"]
		XCTAssertTrue(shown.waitForExistence(timeout: 20), "no request came up")
		XCTAssertEqual(shown.label, "Code \(grantCode)")
		shot(app, "grants pending")

		app.buttons["grant-approve"].tap()
		// The iOS 26 dialog exposes its button twice (measured: "multiple matching elements").
		let confirm = app.buttons["grant-confirm"].firstMatch
		XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Approve did not ask first")
		shot(app, "grants confirm")
		confirm.tap()

		XCTAssertTrue(app.buttons["grant-revoke"].waitForExistence(timeout: 15), "the approved computer is not under Has control")
		XCTAssertFalse(app.staticTexts["grant-code"].exists)
		shot(app, "grants approved")
	}

	private func shot(_ app: XCUIApplication, _ name: String) {
		let a = XCTAttachment(screenshot: app.screenshot())
		a.name = name
		a.lifetime = .keepAlways
		add(a)
	}
}
