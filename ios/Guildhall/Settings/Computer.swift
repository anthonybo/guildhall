import Foundation

/// One machine running guildhall: the Mac, the Windows PC, anything else on the tailnet.
///
/// Only what is not secret lives here, and this is what goes to UserDefaults. The passcode
/// and the control password are kept per computer in the Keychain by `SettingsStore`,
/// under accounts named by `id`, never by the address. So retyping a computer's address keeps
/// its passcode and control password, and they are sent to the new address: correcting a typo
/// or a renamed machine should not mean typing both again. Add a new computer for a new machine.
struct Computer: Codable, Identifiable, Hashable, Sendable {
	let id: UUID
	/// As the owner typed it; empty means "call it after its host" (`displayName`).
	var name: String
	/// As typed. `ServerAddress.parse` gives the validated form.
	var address: String

	init(id: UUID = UUID(), name: String = "", address: String = "") {
		self.id = id
		self.name = name
		self.address = address
	}

	/// The name to show: the one given, else the host's.
	var displayName: String {
		let given = name.trimmingCharacters(in: .whitespacesAndNewlines)
		if !given.isEmpty { return given }
		return Self.defaultName(for: address) ?? "New computer"
	}

	/// What a link names it by, or nil while the address is not valid.
	var hostPort: HostPort? {
		guard case .success(let url) = ServerAddress.parse(address) else { return nil }
		return HostPort(url: url)
	}

	/// A computer nobody has named is called after its host's first label:
	/// `desktop-a1b2c3d` for `desktop-a1b2c3d.tail1234.ts.net`, which is what Tailscale
	/// and Windows call it. An IP address is kept whole, since "100" names nothing.
	static func defaultName(for address: String) -> String? {
		guard case .success(let url) = ServerAddress.parse(address), let host = url.host() else { return nil }
		if HostPort.isIPv4(host) { return host }
		return host.split(separator: ".").first.map(String.init)
	}
}

/// A computer as a link names it: `host:port`, the host lowercased, the port filled in.
///
/// Used only to pick which saved computer a link means. It never carries a code or a
/// credential, and what the screen then shows comes from that computer's own list.
struct HostPort: Hashable, Sendable, CustomStringConvertible {
	let host: String
	let port: Int

	init?(host: String, port: Int) {
		let host = host.lowercased()
		guard Self.isHostName(host) || Self.isIPv4(host), (1...65535).contains(port) else { return nil }
		self.host = host
		self.port = port
	}

	/// A saved computer's validated URL: the port it will really be reached on, so
	/// `http://pc` and `pc:4319` are the same computer.
	init?(url: URL) {
		guard let host = url.host() else { return nil }
		self.init(host: host, port: url.port ?? (url.scheme == "https" ? 443 : ServerAddress.defaultPort))
	}

	/// `host` or `host:port` from a link's `computer=` value. Strict: no scheme, no user,
	/// no path, no percent escapes, a port of plain digits. guildhall's own port when none
	/// is given, as everywhere else.
	init?(link text: String) {
		let parts = text.split(separator: ":", omittingEmptySubsequences: false)
		guard parts.count == 1 || parts.count == 2 else { return nil }
		var port = ServerAddress.defaultPort
		if parts.count == 2 {
			let digits = parts[1]
			guard (1...5).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }), digits.first != "0",
			      let value = Int(digits) else { return nil }
			port = value
		}
		self.init(host: String(parts[0]), port: port)
	}

	var description: String { "\(host):\(port)" }

	/// Four decimal octets, 0-255, no leading zeros.
	static func isIPv4(_ text: String) -> Bool {
		let octets = text.split(separator: ".", omittingEmptySubsequences: false)
		return octets.count == 4 && octets.allSatisfy { o in
			(1...3).contains(o.count) && o.allSatisfy { $0.isASCII && $0.isNumber } && (o.count == 1 || o.first != "0")
				&& Int(o).map { $0 <= 255 } == true
		}
	}

	/// DNS labels of letters, digits and inner hyphens. Not all digits, so a mistyped
	/// IP is not taken for a name.
	static func isHostName(_ text: String) -> Bool {
		guard (1...253).contains(text.count), text.contains(where: \.isLetter) else { return false }
		return text.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
			(1...63).contains(label.count) && label.first != "-" && label.last != "-"
				&& label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
		}
	}

	/// The saved computer `self` names, or nil.
	///
	/// Exact host and port first. Failing that, a bare name matches a saved full name
	/// whose first label it is, or the other way round, and only when exactly one saved
	/// computer does: the PC may announce itself as `desktop-a1b2c3d` while the phone was
	/// given `desktop-a1b2c3d.tail1234.ts.net`. Never an IP against a name.
	func match(in computers: [Computer]) -> Computer? {
		let known = computers.compactMap { c in c.hostPort.map { (c, $0) } }
		if let exact = known.first(where: { $0.1 == self }) { return exact.0 }
		let near = known.filter { $0.1.port == port && $0.1.sameMachineName(as: self) }
		if near.count == 1 { return near[0].0 }
		// A computer reached through `tailscale serve` is saved as https on 443, while its
		// server names itself with the port it listens on (4319), so name+port never matched
		// and the screen pushed the owner toward adding a duplicate (security review). So a
		// computer saved on 443 also answers its server's own port, by name only (never an IP,
		// where the port is what tells two local servers apart), and only when it is the one.
		let fronted = known.filter { $0.1.port == 443 && !Self.isIPv4(host) && ($0.1.host == host || $0.1.sameMachineName(as: self)) }
		return near.isEmpty && fronted.count == 1 ? fronted[0].0 : nil
	}

	private func sameMachineName(as other: HostPort) -> Bool {
		guard !Self.isIPv4(host), !Self.isIPv4(other.host) else { return false }
		let mine = host.split(separator: "."), theirs = other.host.split(separator: ".")
		// One bare, one qualified: anything else either matched exactly or is two names.
		guard (mine.count == 1) != (theirs.count == 1) else { return false }
		return mine.first == theirs.first
	}
}
