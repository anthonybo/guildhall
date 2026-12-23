import Foundation
import UIKit

/// What a `-ui-testing` launch changes, and nothing else does.
///
/// UI tests get settings stored under separate names, wiped at every launch, so a test
/// run never reads or overwrites a simulator's real computers and passwords, and every
/// run starts from the same state. A test that needs computers already saved passes them
/// in the launch environment rather than typing them, so it is about what it tests and
/// not about Settings' text fields.
enum UITesting {
	static let suite = "dev.guildhall.app.ui-testing"

	/// Debug builds only. The app on the phone is a Release build (ios/tools/install.sh), and a
	/// launch argument there must not be able to seed computers or open a chosen link
	/// (security review); UI tests run Debug builds in the simulator.
	static var active: Bool {
		#if DEBUG
		ProcessInfo.processInfo.arguments.contains("-ui-testing")
		#else
		false
		#endif
	}

	/// `GUILDHALL_UI_COMPUTERS`: a JSON array of computers to save, the first current.
	/// Only ever TEST-ONLY codes for a throwaway server, put there by the test itself.
	struct Seed: Decodable {
		let name: String?
		let address: String
		let passcode: String?
		let control: String?
	}

	@MainActor
	static func settings(environment: [String: String] = ProcessInfo.processInfo.environment) -> SettingsStore {
		let defaults = UserDefaults(suiteName: suite)!
		defaults.removePersistentDomain(forName: suite)
		let keychain = Keychain(service: suite)
		for account in (try? keychain.accounts()) ?? [] { try? keychain.delete(account) }
		let settings = SettingsStore(defaults: defaults, keychain: keychain)
		guard let json = environment["GUILDHALL_UI_COMPUTERS"],
		      let seeds = try? JSONDecoder().decode([Seed].self, from: Data(json.utf8)), !seeds.isEmpty else { return settings }
		let blank = settings.current.id
		for (i, seed) in seeds.enumerated() {
			let computer = settings.add(address: seed.address, name: seed.name ?? "")
			settings.setPasscode(seed.passcode ?? "", for: computer.id)
			settings.setControlPassword(seed.control ?? "", for: computer.id)
			if i == 0 { settings.select(computer.id) }
		}
		settings.remove(blank)
		return settings
	}

	#if DEBUG
	/// `GUILDHALL_UI_FAKE_TERMINAL`: a session's screen shows the fixture instead of asking
	/// a server, for tests of the screen's own layout.
	static var fakeTerminal: Bool { active && ProcessInfo.processInfo.environment["GUILDHALL_UI_FAKE_TERMINAL"] != nil }

	/// `GUILDHALL_UI_HAND_BACK`: put a cleared message back into the text view behind
	/// SwiftUI's back, which is the state the phone was seen in (B-44): the app's text empty,
	/// the field still showing the old one. What makes iOS do it was not reproduced.
	@MainActor
	static func handBack(_ text: String) {
		guard active, ProcessInfo.processInfo.environment["GUILDHALL_UI_HAND_BACK"] != nil else { return }
		Task { @MainActor in
			try? await Task.sleep(for: .milliseconds(50))
			TextFieldSync.focused()?.text = text
		}
	}

	/// `GUILDHALL_UI_BLUR_ON_TURN`: "0,150,300": each time the phone is turned upright, put
	/// the keyboard away that many milliseconds into the turn, taking the next each time. A
	/// UI test cannot: it waits for the turn to finish before it can tap.
	@MainActor
	static func blurOnTurn() {
		guard active, let list = ProcessInfo.processInfo.environment["GUILDHALL_UI_BLUR_ON_TURN"] else { return }
		var delays = list.split(separator: ",").compactMap { Int($0) }
		UIDevice.current.beginGeneratingDeviceOrientationNotifications()
		Task { @MainActor in
			for await _ in NotificationCenter.default.notifications(named: UIDevice.orientationDidChangeNotification).map({ _ in () }) {
				guard UIDevice.current.orientation == .portrait, !delays.isEmpty else { continue }
				try? await Task.sleep(for: .milliseconds(delays.removeFirst()))
				UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
			}
		}
	}
	#endif

	/// `GUILDHALL_UI_LINK`: a `guildhall://` link to open once launched. XCUITest's own
	/// `open(_:)` relaunches the app, which would wipe what was seeded above.
	static var link: URL? {
		guard active, let text = ProcessInfo.processInfo.environment["GUILDHALL_UI_LINK"] else { return nil }
		return URL(string: text)
	}
}
