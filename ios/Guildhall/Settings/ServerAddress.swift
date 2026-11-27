import Foundation

/// Turns what someone typed into the server's base URL.
///
/// People type `mymac.tailnet-name.ts.net`, `mymac:4319`, or paste the whole
/// `http://…/` from the browser, so all of those are accepted. The result is always
/// `scheme://host[:port]` with no path, which is what request paths are joined to.
enum ServerAddress {
	/// guildhall's own default (`--port`), used when an http address names no port.
	static let defaultPort = 4319

	enum Problem: Error, Equatable {
		case empty
		case unsupportedScheme
		case missingHost
		case hasPath
		case hasExtras

		var message: String {
			switch self {
			case .empty: "Enter the address of the Mac running guildhall."
			case .unsupportedScheme: "Use an http:// or https:// address."
			case .missingHost: "That address has no host name."
			case .hasPath: "Enter just the server, without a path."
			case .hasExtras: "Remove the ?, # or user name from the address."
			}
		}
	}

	static func parse(_ typed: String) -> Result<URL, Problem> {
		let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !text.isEmpty else { return .failure(.empty) }
		let withScheme = text.contains("://") ? text : "http://" + text
		guard var parts = URLComponents(string: withScheme) else { return .failure(.missingHost) }
		guard let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
			return .failure(.unsupportedScheme)
		}
		guard let host = parts.host, !host.isEmpty, !host.contains(" ") else { return .failure(.missingHost) }
		guard parts.path.isEmpty || parts.path == "/" else { return .failure(.hasPath) }
		guard parts.query == nil, parts.fragment == nil, parts.user == nil, parts.password == nil else {
			return .failure(.hasExtras)
		}
		parts.scheme = scheme
		parts.host = host.lowercased()
		parts.path = ""
		// https without a port is most likely `tailscale serve` on 443, so only
		// plain http gets guildhall's own port filled in.
		if parts.port == nil, scheme == "http" { parts.port = defaultPort }
		guard let url = parts.url else { return .failure(.missingHost) }
		return .success(url)
	}
}
