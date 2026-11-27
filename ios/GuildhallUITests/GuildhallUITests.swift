import XCTest

/// Drives the real app in the simulator. `-ui-testing` gives it blank settings
/// stored under separate names (see GuildhallApp.makeSettings), so these never see
/// or change the simulator's own settings, and never contact a server.
@MainActor
final class GuildhallUITests: XCTestCase {
	private var app: XCUIApplication!

	override func setUp() async throws {
		continueAfterFailure = false
		app = XCUIApplication()
		app.launchArguments = ["-ui-testing"]
		app.launch()
	}

	func testHomeShowsPlaceholder() {
		XCTAssertTrue(app.staticTexts["Sessions will appear here"].waitForExistence(timeout: 10))
	}

	func testSettingsValidatesTheAddress() {
		app.buttons["settings"].tap()
		let address = app.textFields["address"]
		XCTAssertTrue(address.waitForExistence(timeout: 5))
		let test = app.buttons["test-connection"]
		XCTAssertFalse(test.isEnabled, "nothing to test without an address")

		address.tap()
		address.typeText("mymac.example.ts.net")
		XCTAssertEqual(app.staticTexts["address-status"].label, "http://mymac.example.ts.net:4319")
		XCTAssertTrue(test.isEnabled)

		address.typeText("/api")
		XCTAssertEqual(app.staticTexts["address-status"].label, "Enter just the server, without a path.")
		XCTAssertFalse(test.isEnabled)
	}

	func testSessionDeepLinkOpensTheSession() {
		app.open(URL(string: "guildhall://session/starting-4242")!)
		XCTAssertTrue(app.staticTexts["session-id"].waitForExistence(timeout: 10))
		XCTAssertEqual(app.staticTexts["session-id"].label, "starting-4242")
	}

	func testMalformedDeepLinkIsReported() {
		app.open(URL(string: "guildhall://session/not-an-id")!)
		XCTAssertTrue(app.staticTexts["Sessions will appear here"].waitForExistence(timeout: 10))
		let notice = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "could not be opened")).firstMatch
		XCTAssertTrue(notice.waitForExistence(timeout: 5))
		XCTAssertFalse(app.staticTexts["session-id"].exists)
	}
}
