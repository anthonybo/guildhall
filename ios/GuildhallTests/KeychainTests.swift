import Foundation
import Testing

@testable import Guildhall

/// Runs against the real Keychain (the tests are hosted in the app), under a
/// service name of its own so nothing the app stores is touched.
@Suite(.serialized)
struct KeychainTests {
	let keychain = Keychain(service: "dev.guildhall.app.tests.\(UUID().uuidString)")
	let account = "TEST-ONLY-account"

	@Test func missingReadsAsNil() throws {
		#expect(try keychain.read(account) == nil)
	}

	@Test func writeThenRead() throws {
		defer { try? keychain.delete(account) }
		try keychain.write("TEST-ONLY-value", for: account)
		#expect(try keychain.read(account) == "TEST-ONLY-value")
	}

	@Test func overwriteReplaces() throws {
		defer { try? keychain.delete(account) }
		try keychain.write("TEST-ONLY-first", for: account)
		try keychain.write("TEST-ONLY-second", for: account)
		#expect(try keychain.read(account) == "TEST-ONLY-second")
	}

	@Test func emptyDeletes() throws {
		try keychain.write("TEST-ONLY-value", for: account)
		try keychain.write("", for: account)
		#expect(try keychain.read(account) == nil)
	}

	@Test func deleteMissingIsNotAnError() throws {
		try keychain.delete("TEST-ONLY-never-written")
	}

	@Test func unicodeSurvives() throws {
		defer { try? keychain.delete(account) }
		try keychain.write("TEST-ONLY-ñ-🔑", for: account)
		#expect(try keychain.read(account) == "TEST-ONLY-ñ-🔑")
	}

	@Test func servicesAreSeparate() throws {
		let other = Keychain(service: keychain.service + ".other")
		defer { try? keychain.delete(account) }
		try keychain.write("TEST-ONLY-value", for: account)
		#expect(try other.read(account) == nil)
	}

	@MainActor @Test func settingsKeepSecretsOutOfUserDefaults() throws {
		let suite = "dev.guildhall.app.tests.\(UUID().uuidString)"
		let defaults = UserDefaults(suiteName: suite)!
		defer {
			defaults.removePersistentDomain(forName: suite)
			try? keychain.delete(SettingsStore.passcodeAccount)
			try? keychain.delete(SettingsStore.controlPasswordAccount)
		}
		let store = SettingsStore(defaults: defaults, keychain: keychain)
		store.address = "mymac.example.ts.net"
		store.passcode = "TEST-ONLY-passcode"
		store.controlPassword = "TEST-ONLY-control"

		let reloaded = SettingsStore(defaults: defaults, keychain: keychain)
		#expect(reloaded.address == "mymac.example.ts.net")
		#expect(reloaded.passcode == "TEST-ONLY-passcode")
		#expect(reloaded.controlPassword == "TEST-ONLY-control")

		let stored = defaults.persistentDomain(forName: suite) ?? [:]
		let everything = stored.values.map { "\($0)" }.joined()
		#expect(!everything.contains("TEST-ONLY-passcode"))
		#expect(!everything.contains("TEST-ONLY-control"))
	}
}
