import Foundation
import Observation

/// The three things the app needs to reach a server.
///
/// The address is not a secret and lives in UserDefaults. The passcode and the
/// control password are secrets and live only in the Keychain; they are never
/// written to UserDefaults, a log, or a file.
@MainActor
@Observable
final class SettingsStore {
	static let addressKey = "serverAddress"
	static let passcodeAccount = "passcode"
	static let controlPasswordAccount = "controlPassword"

	private let defaults: UserDefaults
	private let keychain: Keychain

	/// The last Keychain failure, shown in Settings rather than swallowed.
	private(set) var storageError: String?

	/// As typed. `serverURL` is the validated form.
	var address: String {
		didSet { defaults.set(address, forKey: Self.addressKey) }
	}

	var passcode: String {
		didSet { store(passcode, Self.passcodeAccount) }
	}

	var controlPassword: String {
		didSet { store(controlPassword, Self.controlPasswordAccount) }
	}

	var addressCheck: Result<URL, ServerAddress.Problem> { ServerAddress.parse(address) }

	var serverURL: URL? { try? addressCheck.get() }

	/// A client for the current settings, or nil until the address is valid.
	var client: APIClient? {
		serverURL.map { APIClient(base: $0, passcode: passcode, controlPassword: controlPassword) }
	}

	init(defaults: UserDefaults = .standard, keychain: Keychain = Keychain(service: "dev.guildhall.app")) {
		self.defaults = defaults
		self.keychain = keychain
		address = defaults.string(forKey: Self.addressKey) ?? ""
		var failure: String?
		func load(_ account: String) -> String {
			do { return try keychain.read(account) ?? "" } catch {
				failure = "\(error)"
				return ""
			}
		}
		passcode = load(Self.passcodeAccount)
		controlPassword = load(Self.controlPasswordAccount)
		storageError = failure
	}

	private func store(_ value: String, _ account: String) {
		do {
			try keychain.write(value, for: account)
			storageError = nil
		} catch {
			storageError = "\(error)"
		}
	}
}
