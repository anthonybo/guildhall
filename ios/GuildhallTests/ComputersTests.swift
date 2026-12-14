import Foundation
import Testing

@testable import Guildhall

/// The saved computers: moving the one server of earlier builds into the list, adding,
/// renaming and removing, and each computer's secrets kept apart. Against the real
/// Keychain under a service of the test's own, as KeychainTests does.
@MainActor @Suite(.serialized)
struct ComputersTests {
	let suite = "dev.guildhall.app.tests.\(UUID().uuidString)"
	let keychain = Keychain(service: "dev.guildhall.app.tests.\(UUID().uuidString)")
	var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

	private func cleanUp() {
		defaults.removePersistentDomain(forName: suite)
		for account in (try? keychain.accounts()) ?? [] { try? keychain.delete(account) }
	}

	private func store() -> SettingsStore { SettingsStore(defaults: defaults, keychain: keychain) }

	/// What a phone running an earlier build has: an address in UserDefaults, two
	/// secrets and a view session in the Keychain under the old names.
	private func seedOldBuild(address: String = "mymac.example.ts.net") throws {
		defaults.set(address, forKey: SettingsStore.addressKey)
		try keychain.write("TEST-ONLY-passcode", for: SettingsStore.passcodeAccount)
		try keychain.write("TEST-ONLY-control", for: SettingsStore.controlPasswordAccount)
		let base = try ServerAddress.parse(address).get()
		try keychain.write("TEST-ONLY-sid", for: KeychainSidStore.legacyAccount(base))
	}

	// MARK: Migration

	@Test func upgradeMovesTheOneServerIntoTheFirstComputer() throws {
		defer { cleanUp() }
		try seedOldBuild()
		let settings = store()
		#expect(settings.computers.count == 1)
		let first = settings.current
		#expect(first.address == "mymac.example.ts.net")
		#expect(first.displayName == "mymac")
		#expect(settings.passcode == "TEST-ONLY-passcode")
		#expect(settings.controlPassword == "TEST-ONLY-control")
		#expect(settings.storageError == nil)
		// The view session came too, so the upgrade costs no sign-in.
		let base = try ServerAddress.parse(first.address).get()
		#expect(KeychainSidStore(computer: first.id, base: base, keychain: keychain).load() == "TEST-ONLY-sid")
		// In the new accounts, by id.
		#expect(try keychain.read(SettingsStore.passcodeAccount(first.id)) == "TEST-ONLY-passcode")
		#expect(try keychain.read(SettingsStore.controlAccount(first.id)) == "TEST-ONLY-control")
		// The old items stay, for an older build reinstalled over this one.
		#expect(try keychain.read(SettingsStore.passcodeAccount) == "TEST-ONLY-passcode")
		#expect(defaults.string(forKey: SettingsStore.addressKey) == "mymac.example.ts.net")

		// Once only: the next launch reads the list, same computer, same secrets.
		let again = store()
		#expect(again.computers == [first])
		#expect(again.currentID == first.id)
		#expect(again.controlPassword == "TEST-ONLY-control")
	}

	/// Removing the upgraded computer removes the old single-computer copies of its secrets
	/// too: the form promises its passwords are deleted from this iPhone (security review).
	@Test func removingTheUpgradedComputerRemovesTheOldCopies() throws {
		defer { cleanUp() }
		try seedOldBuild()
		let settings = store()
		let first = settings.current
		let base = try ServerAddress.parse(first.address).get()
		_ = settings.add(address: "other.example.ts.net")
		settings.remove(first.id)
		#expect(try keychain.read(SettingsStore.passcodeAccount) == nil)
		#expect(try keychain.read(SettingsStore.controlPasswordAccount) == nil)
		#expect(try keychain.read(KeychainSidStore.legacyAccount(base)) == nil)
	}

	/// Later changes are the list's: the old items are never read again, so a password
	/// changed after the upgrade is not undone by the next launch.
	@Test func theUpgradeDoesNotRunTwice() throws {
		defer { cleanUp() }
		try seedOldBuild()
		let settings = store()
		settings.controlPassword = "TEST-ONLY-changed"
		settings.address = "pc.example.ts.net"
		let again = store()
		#expect(again.controlPassword == "TEST-ONLY-changed")
		#expect(again.address == "pc.example.ts.net")
	}

	@Test func aFreshInstallStartsWithOneBlankComputer() {
		defer { cleanUp() }
		let settings = store()
		#expect(settings.computers.count == 1)
		#expect(settings.address.isEmpty && settings.passcode.isEmpty && settings.controlPassword.isEmpty)
		#expect(settings.client == nil)
		#expect(settings.current.displayName == "New computer")
	}

	// MARK: The list

	@Test func addingDoesNotSwitch() {
		defer { cleanUp() }
		let settings = store()
		settings.address = "mac.example.ts.net"
		let mac = settings.currentID
		let pc = settings.add(address: "desktop-a1b2c3d:4319")
		#expect(settings.currentID == mac, "adding the PC must not take the phone off the Mac")
		#expect(settings.computers.map(\.id) == [mac, pc.id])
		#expect(pc.displayName == "desktop-a1b2c3d")
		settings.select(pc.id)
		#expect(settings.currentID == pc.id)
		#expect(store().currentID == pc.id, "the computer in use survives a relaunch")
	}

	@Test func renaming() {
		defer { cleanUp() }
		let settings = store()
		settings.address = "192.0.2.13"
		#expect(settings.current.displayName == "192.0.2.13", "an IP is kept whole")
		settings.rename(settings.currentID, to: "Studio PC")
		#expect(store().current.displayName == "Studio PC")
		settings.rename(settings.currentID, to: "  ")
		#expect(settings.current.displayName == "192.0.2.13", "an empty name falls back to the host")
	}

	@Test func removingDeletesItsSecretsAndSessions() throws {
		defer { cleanUp() }
		let settings = store()
		settings.address = "mac.example.ts.net"
		settings.passcode = "TEST-ONLY-mac-pass"
		let mac = settings.currentID
		let pc = settings.add(address: "pc.example.ts.net")
		settings.setPasscode("TEST-ONLY-pc-pass", for: pc.id)
		settings.setControlPassword("TEST-ONLY-pc-control", for: pc.id)
		let pcBase = try ServerAddress.parse(pc.address).get()
		KeychainSidStore(computer: pc.id, base: pcBase, keychain: keychain).save("TEST-ONLY-pc-sid")
		// A sid from an address the PC had before: removed with it all the same.
		KeychainSidStore(computer: pc.id, base: URL(string: "http://old-pc:4319")!, keychain: keychain).save("TEST-ONLY-old-sid")
		settings.select(pc.id)

		settings.remove(pc.id)
		#expect(settings.computers.map(\.id) == [mac])
		#expect(settings.currentID == mac, "removing the one in use falls back to another")
		let left = try keychain.accounts()
		#expect(!left.contains { $0.contains(pc.id.uuidString) }, "left behind: \(left)")
		#expect(settings.passcode(for: mac) == "TEST-ONLY-mac-pass")

		settings.remove(mac)
		#expect(settings.computers.count == 1, "there is always a computer to fill in")
		#expect(settings.address.isEmpty)
	}

	/// Two computers' codes never cross: by id in the Keychain, never in UserDefaults.
	@Test func eachComputerHasItsOwnSecrets() throws {
		defer { cleanUp() }
		let settings = store()
		settings.address = "mac.example.ts.net"
		settings.passcode = "TEST-ONLY-1111"
		settings.controlPassword = "TEST-ONLY-mac-control"
		let mac = settings.currentID
		let pc = settings.add(address: "pc.example.ts.net")
		settings.setPasscode("TEST-ONLY-2222", for: pc.id)
		settings.setControlPassword("TEST-ONLY-pc-control", for: pc.id)

		let reloaded = store()
		#expect(reloaded.passcode(for: mac) == "TEST-ONLY-1111")
		#expect(reloaded.controlPassword(for: mac) == "TEST-ONLY-mac-control")
		#expect(reloaded.passcode(for: pc.id) == "TEST-ONLY-2222")
		#expect(reloaded.controlPassword(for: pc.id) == "TEST-ONLY-pc-control")
		#expect(reloaded.client(for: pc.id)?.controlPassword == "TEST-ONLY-pc-control")
		#expect(reloaded.client(for: pc.id)?.base.host() == "pc.example.ts.net")

		let everything = (defaults.persistentDomain(forName: suite) ?? [:]).values.map { value in
			(value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
		}.joined()
		#expect(everything.contains("pc.example.ts.net"), "the list itself is in UserDefaults")
		#expect(!everything.contains("TEST-ONLY"), "a secret reached UserDefaults")
	}

	/// Control requests are read from every computer that has both codes.
	@Test func grantConnectionsNeedBothCodesCurrentFirst() {
		defer { cleanUp() }
		let settings = store()
		settings.address = "mac.example.ts.net"
		settings.passcode = "TEST-ONLY-1111"
		let pc = settings.add(address: "pc.example.ts.net")
		settings.setPasscode("TEST-ONLY-2222", for: pc.id)
		settings.setControlPassword("TEST-ONLY-pc", for: pc.id)
		settings.add(address: "")
		#expect(settings.grantConnections.map(\.0.id) == [pc.id], "the Mac has no control password, the third no address")
		settings.controlPassword = "TEST-ONLY-mac"
		#expect(settings.grantConnections.map(\.0.id) == [settings.currentID, pc.id])
	}
}
