import Foundation
import Observation

/// The computers the app knows, which one is current, and each one's secrets.
///
/// The list (id, name, address) is not secret and lives in UserDefaults. Each computer's
/// passcode and control password live only in the Keychain, under accounts named by the
/// computer's id; they are never written to UserDefaults, a log, or a file.
///
/// `address`, `passcode` and `controlPassword` are the CURRENT computer's, so the screens
/// that act on one computer (the list, terminals, history, Settings' fields) read and
/// write them as they did when there was only one.
@MainActor
@Observable
final class SettingsStore {
	static let computersKey = "computers"
	static let currentKey = "currentComputer"

	// Where builds before computers kept the one server. Read by `migrate`, never written.
	static let addressKey = "serverAddress"
	static let passcodeAccount = "passcode"
	static let controlPasswordAccount = "controlPassword"

	static func passcodeAccount(_ id: UUID) -> String { "passcode \(id.uuidString)" }
	static func controlAccount(_ id: UUID) -> String { "controlPassword \(id.uuidString)" }

	private struct Secrets: Equatable {
		var passcode = ""
		var control = ""
	}

	private let defaults: UserDefaults
	let keychain: Keychain

	private(set) var computers: [Computer]
	private(set) var currentID: UUID
	private var secrets: [UUID: Secrets] = [:]

	/// The last Keychain failure, shown in Settings rather than swallowed.
	private(set) var storageError: String?

	init(defaults: UserDefaults = .standard, keychain: Keychain = Keychain(service: "dev.guildhall.app")) {
		self.defaults = defaults
		self.keychain = keychain
		let blank = Computer()
		computers = [blank]
		currentID = blank.id
		if let saved = Self.saved(defaults), !saved.isEmpty {
			computers = saved
			let current = defaults.string(forKey: Self.currentKey).flatMap(UUID.init(uuidString:))
			currentID = saved.first { $0.id == current }?.id ?? saved[0].id
			for c in saved { secrets[c.id] = load(c.id) }
		} else {
			migrate(into: blank)
		}
	}

	private static func saved(_ defaults: UserDefaults) -> [Computer]? {
		defaults.data(forKey: computersKey).flatMap { try? JSONDecoder().decode([Computer].self, from: $0) }
	}

	// MARK: The one server of earlier builds

	/// Turns the single address, passcode and control password of earlier builds into the
	/// first computer, losing nothing.
	///
	/// The list is saved only once every secret has been written to its new account AND
	/// read back, so a Keychain failure part way leaves no list, and the next launch
	/// migrates again from the old items. The old items are left where they were: an
	/// older build reinstalled over this one (the free Apple ID makes that weekly, from
	/// whatever branch is checked out) still finds its settings.
	private func migrate(into first: Computer) {
		var failure: String?
		func read(_ account: String) -> String {
			do { return try keychain.read(account) ?? "" } catch {
				failure = "\(error)"
				return ""
			}
		}
		let address = defaults.string(forKey: Self.addressKey) ?? ""
		let old = Secrets(passcode: read(Self.passcodeAccount), control: read(Self.controlPasswordAccount))
		var computer = first
		computer.address = address
		computers = [computer]
		currentID = computer.id
		secrets[computer.id] = old
		// An old secret that could not be read is not an empty one: saving the list now
		// would make "no password" permanent.
		guard failure == nil else {
			storageError = failure
			return
		}
		do {
			try keychain.write(old.passcode, for: Self.passcodeAccount(computer.id))
			try keychain.write(old.control, for: Self.controlAccount(computer.id))
			guard load(computer.id) == old else {
				storageError = "The passwords could not be moved to the new computer list. They are still kept the old way."
				return
			}
			if case .success(let base) = ServerAddress.parse(address),
			   let sid = try keychain.read(KeychainSidStore.legacyAccount(base)) {
				// Saves one sign-in, which is one of five free passcode tries if anything is off.
				try keychain.write(sid, for: KeychainSidStore(computer: computer.id, base: base, keychain: keychain).account)
			}
		} catch {
			storageError = "\(error)"
			return
		}
		persist()
	}

	private func load(_ id: UUID) -> Secrets {
		var out = Secrets()
		do {
			out.passcode = try keychain.read(Self.passcodeAccount(id)) ?? ""
			out.control = try keychain.read(Self.controlAccount(id)) ?? ""
		} catch {
			storageError = "\(error)"
		}
		return out
	}

	private func persist() {
		if let data = try? JSONEncoder().encode(computers) { defaults.set(data, forKey: Self.computersKey) }
		defaults.set(currentID.uuidString, forKey: Self.currentKey)
	}

	private func store(_ value: String, _ account: String) {
		do {
			try keychain.write(value, for: account)
			storageError = nil
		} catch {
			storageError = "\(error)"
		}
	}

	// MARK: The list

	var current: Computer { computers.first { $0.id == currentID } ?? computers[0] }

	func computer(_ id: UUID) -> Computer? { computers.first { $0.id == id } }

	/// Makes `id` the computer the list, terminals and history act on.
	func select(_ id: UUID) {
		guard computer(id) != nil, id != currentID else { return }
		currentID = id
		persist()
	}

	/// A new computer, not current: adding the PC must not take the phone off the Mac.
	@discardableResult
	func add(address: String = "", name: String = "") -> Computer {
		let computer = Computer(name: name, address: address)
		computers.append(computer)
		secrets[computer.id] = Secrets()
		persist()
		return computer
	}

	/// Forgets a computer and every secret and view session it had. The last one is
	/// replaced by a blank, so there is always a current computer to fill in.
	func remove(_ id: UUID) {
		guard let index = computers.firstIndex(where: { $0.id == id }) else { return }
		let gone = secrets[id] ?? Secrets()
		let goneBase = try? ServerAddress.parse(computers[index].address).get()
		computers.remove(at: index)
		secrets[id] = nil
		do {
			try keychain.delete(Self.passcodeAccount(id))
			try keychain.delete(Self.controlAccount(id))
			for account in try keychain.accounts() where account.hasPrefix(KeychainSidStore.prefix(id)) {
				try keychain.delete(account)
			}
			// The migration leaves the single-computer items in place for an older build. They
			// are this computer's secrets when they hold the same values; removing it said its
			// passwords were deleted from this iPhone, and those copies were not (review).
			let oldPass = (try? keychain.read(Self.passcodeAccount)) ?? nil
			let oldControl = (try? keychain.read(Self.controlPasswordAccount)) ?? nil
			if (oldPass ?? "") == gone.passcode && (oldControl ?? "") == gone.control && (oldPass != nil || oldControl != nil) {
				try keychain.delete(Self.passcodeAccount)
				try keychain.delete(Self.controlPasswordAccount)
				if let goneBase { try keychain.delete(KeychainSidStore.legacyAccount(goneBase)) }
			}
		} catch {
			storageError = "\(error)"
		}
		if computers.isEmpty {
			let blank = Computer()
			computers = [blank]
			secrets[blank.id] = Secrets()
		}
		if id == currentID { currentID = computers[0].id }
		persist()
	}

	func rename(_ id: UUID, to name: String) {
		update(id) { $0.name = name }
	}

	func setAddress(_ address: String, for id: UUID) {
		update(id) { $0.address = address }
	}

	private func update(_ id: UUID, _ change: (inout Computer) -> Void) {
		guard let index = computers.firstIndex(where: { $0.id == id }) else { return }
		change(&computers[index])
		persist()
	}

	// MARK: Secrets

	func passcode(for id: UUID) -> String { secrets[id]?.passcode ?? "" }
	func controlPassword(for id: UUID) -> String { secrets[id]?.control ?? "" }

	func setPasscode(_ value: String, for id: UUID) {
		guard computer(id) != nil else { return }
		secrets[id, default: Secrets()].passcode = value
		store(value, Self.passcodeAccount(id))
	}

	func setControlPassword(_ value: String, for id: UUID) {
		guard computer(id) != nil else { return }
		secrets[id, default: Secrets()].control = value
		store(value, Self.controlAccount(id))
	}

	// MARK: Connecting

	/// A client for `id`, or nil until its address is valid.
	func client(for id: UUID) -> APIClient? {
		guard let computer = computer(id), case .success(let base) = ServerAddress.parse(computer.address) else { return nil }
		return APIClient(base: base, passcode: passcode(for: id), controlPassword: controlPassword(for: id))
	}

	func connection(for id: UUID) -> Connection? {
		client(for: id).map { Connection(computer: id, client: $0) }
	}

	/// Every computer that can be asked for its control requests: a valid address, a
	/// passcode for the list read, and a control password for the gate. Current first.
	var grantConnections: [(Computer, Connection)] {
		let ordered = [current] + computers.filter { $0.id != currentID }
		return ordered.compactMap { c in
			guard let link = connection(for: c.id), !link.client.passcode.isEmpty, !link.client.controlPassword.isEmpty else { return nil }
			return (c, link)
		}
	}

	// MARK: The current computer, as the single-server screens use it

	var address: String {
		get { current.address }
		set { setAddress(newValue, for: currentID) }
	}

	var passcode: String {
		get { passcode(for: currentID) }
		set { setPasscode(newValue, for: currentID) }
	}

	var controlPassword: String {
		get { controlPassword(for: currentID) }
		set { setControlPassword(newValue, for: currentID) }
	}

	var addressCheck: Result<URL, ServerAddress.Problem> { ServerAddress.parse(address) }

	var serverURL: URL? { try? addressCheck.get() }

	/// A client for the current computer, or nil until its address is valid.
	var client: APIClient? { client(for: currentID) }

	var currentConnection: Connection? { connection(for: currentID) }
}
