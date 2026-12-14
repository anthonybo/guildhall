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
	/// Other computers asking to control this Mac (API.md §9).
	case grants
}

enum DeepLink {
	static let scheme = "guildhall"

	/// `guildhall://session/<id>` or `guildhall://grants` to a route, or nil for
	/// anything malformed.
	///
	/// Strict on purpose: extra path parts, a query, or a fragment are refused
	/// rather than ignored, so a link that means something we do not understand
	/// yet does not silently open the wrong thing.
	static func parse(_ url: URL) -> Route? {
		guard url.scheme?.lowercased() == scheme,
			let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
			parts.query == nil, parts.fragment == nil,
			parts.user == nil, parts.password == nil, parts.port == nil
		else { return nil }
		switch parts.host?.lowercased() {
		// The control-request notification's link (API.md §9.1). It names no request:
		// the screen reads them all, so a link that arrives late still shows what is
		// waiting now.
		case "grants": return parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/" ? .grants : nil
		case "session": break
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

	static let grants = URL(string: "\(scheme)://grants")!

	static func url(for id: SessionID) -> URL {
		URL(string: "\(scheme)://session/\(id.rawValue)")!
	}
}
