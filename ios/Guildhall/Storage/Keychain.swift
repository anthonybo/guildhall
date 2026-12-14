import Foundation
import Security

/// Generic-password items under one service name: each computer's passcode and control
/// password, and its view sessions.
///
/// Small on purpose. The Keychain API is a dictionary of magic constants and the
/// only operations this app needs are read, write and delete of a short string.
struct Keychain: Sendable {
	let service: String

	struct Failure: Error, Equatable, CustomStringConvertible {
		let status: OSStatus
		var description: String {
			let text = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
			return "Keychain error \(status): \(text)"
		}
	}

	private func base(_ account: String) -> [String: Any] {
		[
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: account,
		]
	}

	/// The stored string, or nil when there is none.
	func read(_ account: String) throws -> String? {
		var query = base(account)
		query[kSecReturnData as String] = true
		query[kSecMatchLimit as String] = kSecMatchLimitOne
		var out: CFTypeRef?
		let status = SecItemCopyMatching(query as CFDictionary, &out)
		if status == errSecItemNotFound { return nil }
		guard status == errSecSuccess else { throw Failure(status: status) }
		guard let data = out as? Data else { return nil }
		return String(data: data, encoding: .utf8)
	}

	/// Stores `value`, replacing what was there. An empty string deletes the item,
	/// so "cleared the field" and "never set" read back the same way.
	func write(_ value: String, for account: String) throws {
		if value.isEmpty { return try delete(account) }
		let data = Data(value.utf8)
		let update = SecItemUpdate(
			base(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
		if update == errSecSuccess { return }
		guard update == errSecItemNotFound else { throw Failure(status: update) }
		var add = base(account)
		add[kSecValueData as String] = data
		// This device only, and readable after the first unlock: the passwords are
		// for a server on this phone's tailnet, so they have no business in an
		// iCloud Keychain backup, and a later background refresh must be able to
		// read them while the phone is locked.
		add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
		let status = SecItemAdd(add as CFDictionary, nil)
		guard status == errSecSuccess else { throw Failure(status: status) }
	}

	/// Every account stored under this service. For removing a computer, whose view
	/// sessions are kept one per address it has had.
	func accounts() throws -> [String] {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecReturnAttributes as String: true,
			kSecMatchLimit as String: kSecMatchLimitAll,
		]
		var out: CFTypeRef?
		let status = SecItemCopyMatching(query as CFDictionary, &out)
		if status == errSecItemNotFound { return [] }
		guard status == errSecSuccess else { throw Failure(status: status) }
		return (out as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
	}

	func delete(_ account: String) throws {
		let status = SecItemDelete(base(account) as CFDictionary)
		guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
	}
}
