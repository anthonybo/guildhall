import XCTest

/// The desktop card, its full screen, and the process list with End, against a real,
/// throwaway server whose desktop helper is the stand-in (tools/fake-desktop-helper.mjs):
///
///     GUILDHALL_CONFIG_DIR=<tmp> guildhall --set-passcode / --set-control-password / --set-control on
///     GUILDHALL_DESKTOP_HELPER=tools/fake-desktop-helper.mjs FAKE_DESKTOP_JPEG=<a jpeg> \
///       GUILDHALL_CONFIG_DIR=<tmp> guildhall --headless --demo --no-awake --port <port>
///
/// then `TEST_RUNNER_GUILDHALL_E2E_URL/_PASSCODE/_CONTROL=… tools/test.sh desktop`. The
/// computer is seeded, not typed. Every process is invented; End removes one from the
/// stand-in's list and ends nothing. Skipped without that setup.
@MainActor
final class LiveDesktopUITests: XCTestCase {
	func testDesktopCardFullScreenAndProcesses() throws {
		let env = ProcessInfo.processInfo.environment
		guard let url = env["GUILDHALL_E2E_URL"], let code = env["GUILDHALL_E2E_PASSCODE"], let control = env["GUILDHALL_E2E_CONTROL"] else {
			throw XCTSkip("needs a throwaway server with the stand-in desktop helper")
		}
		continueAfterFailure = false
		let app = XCUIApplication()
		app.launchArguments = ["-ui-testing"]
		let seed = [["name": "Test PC", "address": url, "passcode": code, "control": control]]
		app.launchEnvironment["GUILDHALL_UI_COMPUTERS"] = String(data: try JSONSerialization.data(withJSONObject: seed), encoding: .utf8)
		app.launch()

		app.buttons["computer-menu"].tap()
		app.buttons["open-desktop"].tap()
		let card = app.descendants(matching: .any)["desktop-card"]
		XCTAssertTrue(card.waitForExistence(timeout: 15), "the desktop card did not open")
		sleep(3) // a picture or two
		shot(app, "desktop card")

		card.tap()
		XCTAssertTrue(app.buttons["desktop-shrink"].waitForExistence(timeout: 10), "tapping the card did not open full screen")
		sleep(2)
		shot(app, "desktop full screen")
		// Zoomed in, the part in sight is fetched at the computer's own pixels (B-40):
		// the stand-in's text has to be as sharp here as a screenshot of it.
		let picture = app.descendants(matching: .any)["desktop-picture"]
		picture.pinch(withScale: 6, velocity: 4)
		sleep(4)
		shot(app, "desktop zoomed in")
		app.buttons["desktop-shrink"].tap()
		XCTAssertTrue(card.waitForExistence(timeout: 10), "the card did not come back")

		app.buttons["computer-menu"].tap()
		app.buttons["open-processes"].tap()
		let game = app.staticTexts["PathOfExileSteam"]
		XCTAssertTrue(game.waitForExistence(timeout: 15), "the process list did not load")
		sleep(1)
		shot(app, "processes sheet")

		XCTAssertTrue(card.exists && card.frame.maxY < app.frame.midY, "the card should move above the sheet, so the game stays in sight")
		app.buttons["End PathOfExileSteam"].firstMatch.tap()
		let confirm = app.buttons["processes-confirm-end"].firstMatch
		XCTAssertTrue(confirm.waitForExistence(timeout: 5), "End did not ask first")
		shot(app, "processes confirm")
		confirm.tap()
		XCTAssertTrue(app.staticTexts["Ended PathOfExileSteam."].waitForExistence(timeout: 10), "no word that it was ended")
		shot(app, "processes ended")
	}

	private func shot(_ app: XCUIApplication, _ name: String) {
		let a = XCTAttachment(screenshot: app.screenshot())
		a.name = name
		a.lifetime = .keepAlways
		add(a)
	}
}
