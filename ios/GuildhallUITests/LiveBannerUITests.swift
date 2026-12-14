import XCTest

/// The home screen's control-request banner against a real, throwaway server with control
/// on and one request waiting (`guildhall --on 127.0.0.1:<port> request` from a second
/// scratch config). The computer is seeded through the launch environment (`UITesting`).
/// Checks the banner shows that server's code and that a tap lands on Control requests
/// with the same code. Taps only: it never approves or denies. Skipped without that setup.
@MainActor
final class LiveBannerUITests: XCTestCase {
	func testBannerOpensTheWaitingRequest() throws {
		let env = ProcessInfo.processInfo.environment
		guard let computers = env["GUILDHALL_E2E_COMPUTERS"], let grantCode = env["GUILDHALL_E2E_GRANT_CODE"] else {
			throw XCTSkip("needs a throwaway server with a control request waiting")
		}
		continueAfterFailure = false
		let app = XCUIApplication()
		app.launchArguments = ["-ui-testing"]
		app.launchEnvironment = ["GUILDHALL_UI_COMPUTERS": computers]
		app.launch()

		let line = app.buttons["grants-banner-line"].firstMatch
		XCTAssertTrue(line.waitForExistence(timeout: 30), "no banner on the home screen")
		XCTAssertTrue(line.label.contains("code \(grantCode)"), "the banner says \(line.label)")
		XCTAssertEqual(app.buttons["computer-menu"].value as? String, "1 asking for control")
		shot(app, "home with the banner")

		line.tap()
		let shown = app.staticTexts["grant-code"]
		XCTAssertTrue(shown.waitForExistence(timeout: 20), "the tap did not open the request")
		XCTAssertEqual(shown.label, "Code \(grantCode)")
		shot(app, "control requests from the banner")

		// Back home: the banner is still there, read again rather than left behind.
		app.navigationBars.buttons.element(boundBy: 0).tap()
		XCTAssertTrue(line.waitForExistence(timeout: 20))
	}

	private func shot(_ app: XCUIApplication, _ name: String) {
		let a = XCTAttachment(screenshot: app.screenshot())
		a.name = name
		a.lifetime = .keepAlways
		add(a)
	}
}
