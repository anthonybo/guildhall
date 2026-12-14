import XCTest

/// Two throwaway servers, A and B, both saved with A in use, and a control request waiting
/// on B. The app opens `guildhall://grants?computer=<B>` and approves B's request. Proves
/// the link reaches the right computer when it is not the one in use, and that the
/// approval goes to B with B's password.
///
/// The computers are seeded through the launch environment (`UITesting`), not typed, and
/// the link is opened from it too: XCUITest's `open(_:)` relaunches the app. Skipped
/// without that setup. Approves only the code the test was told to expect.
@MainActor
final class LiveComputersUITests: XCTestCase {
	func testApprovesOnTheLinkedComputer() throws {
		let env = ProcessInfo.processInfo.environment
		guard let computers = env["GUILDHALL_E2E_COMPUTERS"], let link = env["GUILDHALL_E2E_LINK"],
		      let grantCode = env["GUILDHALL_E2E_GRANT_CODE"], let name = env["GUILDHALL_E2E_COMPUTER_NAME"] else {
			throw XCTSkip("needs two throwaway servers with a control request waiting on the second")
		}
		continueAfterFailure = false
		let app = XCUIApplication()
		app.launchArguments = ["-ui-testing"]
		app.launchEnvironment = ["GUILDHALL_UI_COMPUTERS": computers]
		app.launch()
		// Home first, on computer A.
		XCTAssertTrue(app.buttons["computer-menu"].waitForExistence(timeout: 10))
		shot(app, "home on A")
		app.terminate()

		app.launchEnvironment = ["GUILDHALL_UI_COMPUTERS": computers, "GUILDHALL_UI_LINK": link]
		app.launch()
		let shown = app.staticTexts["grant-code"]
		XCTAssertTrue(shown.waitForExistence(timeout: 30), "no request came up")
		XCTAssertEqual(shown.label, "Code \(grantCode)")
		XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.exists,
		              "the section does not name \(name)")
		shot(app, "grants on B from the link")

		app.buttons["grant-approve"].tap()
		let confirm = app.buttons["grant-confirm"].firstMatch
		XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Approve did not ask first")
		shot(app, "confirm names B")
		confirm.tap()

		XCTAssertTrue(app.buttons["grant-revoke"].waitForExistence(timeout: 15), "the approved computer is not under its grants")
		shot(app, "approved on B")
	}

	private func shot(_ app: XCUIApplication, _ name: String) {
		let a = XCTAttachment(screenshot: app.screenshot())
		a.name = name
		a.lifetime = .keepAlways
		add(a)
	}
}
