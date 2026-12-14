import Foundation

/// Why the control gate said no (API.md §0.3). Every one of these stops control
/// traffic until the person does something, because a request with a wrong password
/// burns a try and polling through them is what locked a phone out for 30 minutes.
enum ControlRefusal: Equatable, Sendable {
	/// 403 `control is off`: a setting on the Mac, not a credential problem.
	case off
	/// 403 `control is loopback or tailnet only`: this phone reached the Mac some way
	/// other than the tailnet (a LAN address is always refused).
	case notOnTailnet
	/// 401 JSON `wrong control password`: missing or wrong, and it counted as a try.
	case wrongPassword
	/// 429 `too many wrong tries, wait Ns`: the server's own words, wait included.
	case locked(String)
	/// A 403 in words this app does not know, from a newer server. Still a stop.
	case refused(String)

	var message: String {
		switch self {
		case .off: "Control is turned off on the Mac."
		case .notOnTailnet: "Control only works over Tailscale. Connect this iPhone to your tailnet and use the Mac's ts.net name."
		case .wrongPassword: "The control password was not accepted. Check it in Settings."
		case .locked(let words): "Too many wrong control passwords: \(words)."
		case .refused(let words): "Control was refused: \(words)"
		}
	}
}

enum APIError: Error, Equatable, Sendable {
	/// No server address, or no passcode, in Settings.
	case notConfigured(String)
	/// 401 on `POST /auth` (API.md §0.1).
	case wrongPasscode
	/// 429 on `POST /auth`. The wait is only in the HTML, so it is not retried.
	case passcodeLocked
	/// A view route answered 401 HTML even after signing in again.
	case signedOut
	case control(ControlRefusal)
	/// 503: the server cannot drive cmux at all; its own sentence says what to do.
	case cmuxUnavailable(String)
	/// Any other status, with the server's `error` text when it sent one.
	case server(status: Int, message: String?)
	/// iOS refused plain http to this host before sending anything.
	case blockedByTransportSecurity
	/// The request did not complete. For a send this is NOT evidence the message
	/// failed (API.md §5): retry with the same idempotency key.
	case timedOut
	case unreachable(String)
	case badResponse(String)

	var message: String {
		switch self {
		case .notConfigured(let why): why
		case .wrongPasscode: "The passcode was not accepted."
		case .passcodeLocked: "Too many wrong passcodes. Wait a while, then try again."
		case .signedOut: "The server signed this iPhone out. Check the passcode in Settings."
		case .control(let refusal): refusal.message
		case .cmuxUnavailable(let words): words
		case .server(let status, let message): message.map { "\($0) (HTTP \(status))" } ?? "The server answered with an error (HTTP \(status))."
		case .blockedByTransportSecurity: "iOS refused plain http to this host. Use the Mac's MagicDNS name (….ts.net) or an https address."
		case .timedOut: "The server did not answer in time."
		case .unreachable(let why): "Could not reach the server: \(why)"
		case .badResponse(let why): "The server's answer made no sense: \(why)"
		}
	}

	/// Whether the person has to change something before trying again. The feed
	/// stops on these instead of retrying, because retrying a wrong passcode burns
	/// one of the five free tries (API.md §0, `src/auth.ts:195-222`).
	var needsPerson: Bool {
		switch self {
		case .notConfigured, .wrongPasscode, .passcodeLocked, .signedOut, .control, .blockedByTransportSecurity: true
		default: false
		}
	}

	static func from(transport error: Error) -> APIError {
		let ns = error as NSError
		guard ns.domain == NSURLErrorDomain else { return .unreachable(ns.localizedDescription) }
		switch ns.code {
		case NSURLErrorAppTransportSecurityRequiresSecureConnection: return .blockedByTransportSecurity
		case NSURLErrorTimedOut: return .timedOut
		default: return .unreachable(ns.localizedDescription)
		}
	}
}

/// One reply, with the two facts every caller branches on.
struct APIResponse: Sendable {
	let status: Int
	let data: Data
	let headers: [String: String]

	init(_ http: HTTPURLResponse, data: Data) {
		status = http.statusCode
		self.data = data
		var lowered: [String: String] = [:]
		for (key, value) in http.allHeaderFields {
			if let key = key as? String, let value = value as? String { lowered[key.lowercased()] = value }
		}
		headers = lowered
	}

	func header(_ name: String) -> String? { headers[name.lowercased()] }

	/// The login page. A 401 that is HTML means the VIEW session is invalid; a 401
	/// that is JSON means the control password is wrong (API.md §0.2).
	var isHTML: Bool { header("content-type")?.lowercased().hasPrefix("text/html") ?? false }

	var isJSON: Bool { header("content-type")?.lowercased().hasPrefix("application/json") ?? false }

	/// `{"error": "..."}`, which every JSON refusal carries (API.md §0.3).
	var errorText: String? {
		struct Body: Decodable { let error: String? }
		return (try? JSONDecoder().decode(Body.self, from: data))?.error
	}

	/// The control gate's refusal, if this is one. Only JSON counts: an HTML 401 is the
	/// view gate, which is answered by signing in again, not by stopping.
	var controlRefusal: ControlRefusal? {
		guard !isHTML else { return nil }
		let text = errorText ?? ""
		switch status {
		case 401: return .wrongPassword
		// Approving a 17th grant is a 429 too (API.md §9.4), but it is answered AFTER the
		// password was accepted: latching it as a lockout would stop every control screen
		// and tell the owner they typed a wrong password they never typed.
		case 429 where text.hasPrefix("too many grants"): return nil
		case 429: return .locked(text.isEmpty ? "wait" : text)
		case 403:
			if text.contains("tailnet") { return .notOnTailnet }
			// "control is off", and any 403 from a newer server whose words we do not
			// know: still a refusal, so still a stop.
			return text.contains("off") ? .off : .refused(text)
		default: return nil
		}
	}
}
