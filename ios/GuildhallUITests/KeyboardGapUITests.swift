import XCTest

/// The message box goes back to the bottom of the screen however the keyboard goes away.
/// On the phone it was left about 200 pt up with nothing under it (B-43). Runs on the
/// fixture terminal, so it needs no server.
@MainActor
final class KeyboardGapUITests: XCTestCase {
	private var app: XCUIApplication!
	private var rest: CGFloat = 0
	private var composer: XCUIElement { app.descendants(matching: .any)["terminal-composer"] }
	private var grid: XCUIElement { app.descendants(matching: .any)["terminal-grid"] }

	override func setUp() async throws {
		continueAfterFailure = true
		XCUIDevice.shared.orientation = .portrait
		app = XCUIApplication()
		app.launchArguments = ["-ui-testing"]
		app.launchEnvironment["GUILDHALL_UI_COMPUTERS"] = #"[{"name":"Test","address":"http://127.0.0.1:9","passcode":"TEST-ONLY-code","control":"TEST-ONLY-control"}]"#
		app.launchEnvironment["GUILDHALL_UI_LINK"] = "guildhall://session/00000000-0000-4000-8000-000000000001"
		app.launchEnvironment["GUILDHALL_UI_FAKE_TERMINAL"] = "1"
		if name.contains("MidTurn") { app.launchEnvironment["GUILDHALL_UI_BLUR_ON_TURN"] = Self.delays.map(String.init).joined(separator: ",") }
		app.launch()
		XCTAssertTrue(grid.waitForExistence(timeout: 20), "the fixture terminal did not open")
		sleep(1)
		rest = composer.frame.maxY
	}

	func testTapAndDrags() {
		check("tap on the screen") { grid.tap() }
		for dy in [0.12, 0.2, 0.3, 0.45] {
			for speed in [XCUIGestureVelocity(60), .slow, .fast] {
				check("drag to \(dy) at \(speed.rawValue)") { drag(by: dy, speed: speed, hold: 0.4); print("KEYGAP   after the drag: box \(composer.frame.maxY) keyboards \(app.keyboards.count)"); putAway() }
			}
		}
	}

	func testLeavingTheApp() {
		check("home and back") { home(); putAway() }
		check("drag, then home at once") { drag(by: 0.25, speed: 400, hold: 0); home(); putAway() }
		check("tap away, then home at once") { grid.tap(); home() }
	}

	func testMenusAndScreens() {
		check("title menu") {
			app.buttons["terminal-more"].tap(); sleep(1)
			app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.55)).tap(); sleep(1); putAway()
		}
		check("history and back") { app.buttons["history"].tap(); sleep(2); app.navigationBars.buttons.element(boundBy: 0).tap(); sleep(1); putAway() }
		check("processes sheet") { app.buttons["open-processes"].tap(); sleep(2); app.swipeDown(velocity: .fast); sleep(1); putAway() }
		check("half a back swipe") {
			let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.3))
			from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.3)), withVelocity: .slow, thenHoldForDuration: 0.5)
			sleep(1); putAway()
		}
		check("turned and back") { XCUIDevice.shared.orientation = .landscapeLeft; sleep(1); XCUIDevice.shared.orientation = .portrait; sleep(1); putAway() }
	}

	private static let delays = [0, 60, 120, 200, 300, 450, 700]

	/// The keyboard goes away while the phone is turning upright.
	func testMidTurn() {
		for ms in Self.delays { check("put away \(ms) ms into the turn") { turn(.landscapeLeft); XCUIDevice.shared.orientation = .portrait; sleep(2) } }
	}

	/// Typing sideways, then upright again by every way out of the screen.
	func testTurnedWhileAway() {
		check("sideways: put away, turned") { turn(.landscapeLeft); note("sideways"); putAway(); turn(.portrait) }
		check("sideways: turned at once after putting away") { turn(.landscapeLeft); putAway(); XCUIDevice.shared.orientation = .portrait; sleep(2) }
		check("sideways: home, turned, back") {
			turn(.landscapeLeft); XCUIDevice.shared.press(.home); sleep(1); turn(.portrait); app.activate(); sleep(2); note("back"); putAway()
		}
		check("sideways: home and turned, back, never touched") {
			turn(.landscapeLeft); putAway(); composer.tap(); sleep(1); XCUIDevice.shared.press(.home); XCUIDevice.shared.orientation = .portrait; sleep(1); app.activate(); sleep(2); note("back"); putAway()
		}
	}

	func testTurnedUnderAnotherScreen() {
		check("sideways: history, turned, back") { turn(.landscapeLeft); app.buttons["history"].tap(); sleep(1); turn(.portrait); app.navigationBars.buttons.element(boundBy: 0).tap(); sleep(1); note("back"); putAway() }
		check("sideways: processes, turned, closed") { turn(.landscapeLeft); app.buttons["open-processes"].tap(); sleep(1); turn(.portrait); app.swipeDown(velocity: .fast); sleep(1); note("back"); putAway() }
	}

	/// The app crashed here (AttributeGraph, from iOS's keyboard tracking) on 2026-12-23.
	func testTurnedUnderTheTitleMenu() {
		check("sideways: title menu, turned") { turn(.landscapeLeft); app.buttons["terminal-more"].tap(); sleep(1); turn(.portrait); note("turned"); app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap(); sleep(1); putAway() }
	}

	func testTurnedUnderThePaperclipMenu() {
		check("sideways: paperclip menu, turned") { turn(.landscapeLeft); app.buttons["composer-attach"].tap(); sleep(1); turn(.portrait); note("turned"); app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap(); sleep(1); putAway() }
	}

	/// The keyboard goes, or changes size, while the session's screen is under another.
	func testKeyboardChangesWhileCovered() {
		check("sideways: put away, history, turned, back") { turn(.landscapeLeft); putAway(); app.buttons["history"].tap(); sleep(1); turn(.portrait); back(); note("back"); putAway() }
		check("history, sideways, back, turned") { app.buttons["history"].tap(); sleep(1); turn(.landscapeLeft); back(); note("back"); putAway(); turn(.portrait) }
		check("history, sideways, back, turned up") { app.buttons["history"].tap(); sleep(1); turn(.landscapeLeft); back(); turn(.portrait); note("turned"); putAway() }
		check("sideways: history, home, turned, back") {
			turn(.landscapeLeft); app.buttons["history"].tap(); sleep(1); XCUIDevice.shared.press(.home); sleep(1); turn(.portrait); app.activate(); sleep(1); back(); note("back"); putAway()
		}
		check("sideways: searching processes, turned, closed") {
			turn(.landscapeLeft); app.buttons["open-processes"].tap(); sleep(1)
			let search = app.searchFields.firstMatch
			if search.waitForExistence(timeout: 2) { search.tap(); sleep(1) }
			turn(.portrait); app.swipeDown(velocity: .fast); sleep(1); app.swipeDown(velocity: .fast); sleep(1); note("back"); putAway()
		}
	}

	private func back() { app.navigationBars.buttons.element(boundBy: 0).tap(); sleep(1) }
	private func turn(_ to: UIDeviceOrientation) { XCUIDevice.shared.orientation = to; sleep(1) }
	private func note(_ what: String) {
		print("KEYGAP   \(what): window \(app.frame.size) box \(composer.exists ? composer.frame.maxY : -1) keyboard \(app.keyboards.count > 0 ? app.keyboards.firstMatch.frame : .zero)")
		let picture = XCTAttachment(screenshot: app.screenshot())
		picture.name = what
		picture.lifetime = .keepAlways
		add(picture)
		if app.keyboards.count > 0, composer.exists {
			// 44 for the suggestions above the keys, which the keyboard's frame leaves out.
			XCTAssertLessThan(composer.frame.maxY, app.keyboards.firstMatch.frame.minY - 50, "\(what): the keyboard covers the box")
		}
	}

	/// A tap at a fixed place on the screen: asked to tap the grid itself while a menu was
	/// closing over it, XCUITest tapped at {-1, -1}, which is nowhere.
	private func putAway() {
		if app.keyboards.count > 0, grid.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap() }
	}

	private func home() { XCUIDevice.shared.press(.home); sleep(2); app.activate(); sleep(1) }

	/// Down through the screen from its lower part, which carries the keyboard with it.
	private func drag(by dy: Double, speed: XCUIGestureVelocity, hold: TimeInterval) {
		let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
		let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 + dy))
		from.press(forDuration: 0.05, thenDragTo: to, withVelocity: speed, thenHoldForDuration: hold)
	}

	private func check(_ way: String, _ leave: () -> Void) {
		guard composer.exists else { return XCTFail("\(way): no message box to start from") }
		composer.tap()
		XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "\(way): no keyboard to put away")
		let raised = composer.frame.maxY
		XCTAssertLessThan(raised, rest - 100, "\(way): the keyboard did not lift the box")
		leave()
		sleep(1)
		let now = composer.exists ? composer.frame.maxY : -1
		print("KEYGAP \(way): rest \(rest) raised \(raised) now \(now) keyboards \(app.keyboards.count)")
		XCTAssertEqual(now, rest, accuracy: 2, "\(way): the box was left \(rest - now) pt up")
		if abs(now - rest) > 2 {
			let shot = XCTAttachment(screenshot: app.screenshot())
			shot.name = way
			shot.lifetime = .keepAlways
			add(shot)
		}
	}
}
