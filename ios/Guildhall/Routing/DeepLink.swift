import Foundation

/// A session's id as the server names it.
///
/// Two shapes exist: the UUID Claude Code gives a running session, and
/// `starting-<pid>` for one the server can see launching before Claude Code has
/// assigned it an id. Anything else is refused at the door, because a deep link is
/// input from outside the app (a notification, a pasted link) and the id ends up in
/// request paths.
struct SessionID: Hashable, Sendable, CustomStringConvertible {
	let rawValue: String

	init?(_ raw: String) {
		guard SessionID.isValid(raw) else { return nil }
		rawValue = raw
	}

	var description: String { rawValue }

	static func isValid(_ raw: String) -> Bool {
		if raw.count == 36, UUID(uuidString: raw) != nil { return true }
		let prefix = "starting-"
		guard raw.hasPrefix(prefix) else { return false }
		let pid = raw.dropFirst(prefix.count)
		// A pid is a positive decimal integer. Ten digits is past any real pid and
		// keeps a link from smuggling an arbitrarily long string through.
		guard (1...10).contains(pid.count), pid.allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
		return pid.first != "0"
	}
}

/// Somewhere in the app a link or a tap can take you.
enum Route: Hashable, Sendable {
	case session(SessionID)
	case settings
	/// Computers being asked for control by other computers (API.md §9): every saved
	/// computer's requests, or only the one a link named.
	case grants(HostPort?)
	/// One saved computer's name, address and codes.
	case computer(UUID)
	/// The saved computers: rename, remove, add.
	case computers

	/// Control requests for every computer.
	static let allGrants = Route.grants(nil)

	/// A screen where secrets are typed. The connection is not rebuilt while one is on
	/// top: a half-typed passcode sent to `/auth` is a failed try.
	var isForm: Bool {
		switch self {
		case .settings, .computer, .computers: true
		case .session, .grants: false
		}
	}
}

enum DeepLink {
	static let scheme = "guildhall"

	/// `guildhall://session/<id>`, `guildhall://grants` or
	/// `guildhall://grants?computer=<host>[:<port>]` to a route, or nil for anything
	/// malformed.
	///
	/// Strict on purpose: extra path parts, an unknown query, or a fragment are refused
	/// rather than ignored, so a link that means something we do not understand
	/// yet does not silently open the wrong thing.
	static func parse(_ url: URL) -> Route? {
		guard url.scheme?.lowercased() == scheme,
			let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
			parts.fragment == nil,
			parts.user == nil, parts.password == nil, parts.port == nil
		else { return nil }
		switch parts.host?.lowercased() {
		// The control-request notification's link (API.md §9.1). It names no request:
		// the screen reads them all, so a link that arrives late still shows what is
		// waiting now.
		case "grants":
			guard parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/" else { return nil }
			guard let query = parts.percentEncodedQuery else { return .allGrants }
			return grantsComputer(query).map { .grants($0) }
		// `?computer=` is which saved computer the session is on (a notification from the
		// PC); the route itself is the same. `sessionComputer` reads it.
		case "session":
			if let query = parts.percentEncodedQuery, grantsComputer(query) == nil { return nil }
		default: return nil
		}
		let segments = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
		// The ENCODED path, so `starting%2D12` stays a string with a % in it and fails the
		// id check. The decoded `path` turned it into "starting-12" and let it through.
		// "/<id>" splits into ["", "<id>"]; anything else has extra parts.
		guard segments.count == 2, segments[0].isEmpty,
			let id = SessionID(String(segments[1]))
		else { return nil }
		return .session(id)
	}

	/// `computer=<host>[:<port>]` and nothing else: one key, once, its value unescaped.
	///
	/// Only which computer's requests to show. The code on screen always comes from that
	/// computer's own list (API.md §9.3), never from a link, which anyone can write.
	/// Escapes are refused rather than decoded, as for session ids: `%3A` is not a colon
	/// here, and a host never needs one.
	private static func grantsComputer(_ query: String) -> HostPort? {
		let key = "computer="
		guard query.hasPrefix(key), !query.contains("&"), !query.contains("%") else { return nil }
		return HostPort(link: String(query.dropFirst(key.count)))
	}

	/// The computer a session link names (`guildhall://session/<id>?computer=<host>:<port>`),
	/// or nil for a link without one or that is not a valid session link. Only a pointer:
	/// the app opens it on a computer already saved here, never adds one.
	static func sessionComputer(_ url: URL) -> HostPort? {
		guard case .session = parse(url),
			let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
		else { return nil }
		return grantsComputer(query)
	}

	static let grants = URL(string: "\(scheme)://grants")!

	static func grants(for computer: HostPort) -> URL {
		URL(string: "\(scheme)://grants?computer=\(computer)")!
	}

	static func url(for id: SessionID) -> URL {
		URL(string: "\(scheme)://session/\(id.rawValue)")!
	}
}
