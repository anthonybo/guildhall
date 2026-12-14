import Foundation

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

	/// `GUILDHALL_UI_LINK`: a `guildhall://` link to open once launched. XCUITest's own
	/// `open(_:)` relaunches the app, which would wipe what was seeded above.
	static var link: URL? {
		guard active, let text = ProcessInfo.processInfo.environment["GUILDHALL_UI_LINK"] else { return nil }
		return URL(string: text)
	}
}
