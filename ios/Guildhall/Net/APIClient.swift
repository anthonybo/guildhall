import Foundation

/// Builds requests to the guildhall server. Pure: it sends nothing and stores nothing,
/// so what goes on the wire can be tested without a network (see `GuildhallAPI` for
/// the part that sends).
///
/// Two methods on purpose (API.md §0): `viewRequest` can never carry the control
/// password, and only `controlRequest` adds it. A read that carried the password by
/// accident would be harmless once — but the header on a request that is refused
/// counts as a failed try, which is how the browser locked a phone out.
struct APIClient: Sendable, Equatable {
	let base: URL
	let passcode: String
	let controlPassword: String

	/// The control password's header (API.md §0, `src/serve/reads.ts:189`).
	static let controlHeader = "x-guildhall-control"

	/// Long enough for a phone waking its tailnet connection, short enough that
	/// "Test connection" answers while someone is still looking at it.
	static let defaultTimeout: TimeInterval = 15

	/// `POST /auth` with the passcode as a form body (API.md §0.1). The only request
	/// that carries the passcode; everything after it carries the session id instead.
	func authRequest() -> URLRequest {
		var request = URLRequest(url: url("/auth"))
		request.httpMethod = "POST"
		request.timeoutInterval = Self.defaultTimeout
		request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
		var form = URLComponents()
		form.queryItems = [URLQueryItem(name: "code", value: passcode)]
		// URLComponents leaves `+` alone, which a form body reads as a space.
		let body = (form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
		request.httpBody = Data(body.utf8)
		return request
	}

	/// A request behind the view gate only: the session id, never the control password.
	func viewRequest(_ path: String, query: [URLQueryItem] = [], sid: String?) -> URLRequest {
		var request = URLRequest(url: url(path, query: query))
		request.timeoutInterval = Self.defaultTimeout
		if let sid { request.setValue("Bearer \(sid)", forHTTPHeaderField: "Authorization") }
		return request
	}

	/// A control route (API.md §0.2 items 2 and 6): the session id AND the control
	/// password. POST routes get a JSON body, unless the caller labels it otherwise:
	/// `/api/upload` takes raw image bytes, and calling those JSON would be a lie the
	/// server happens not to check.
	func controlRequest(
		_ path: String, query: [URLQueryItem] = [], method: String = "GET", json: Data? = nil,
		sid: String?, timeout: TimeInterval = defaultTimeout, headers: [String: String] = [:]
	) -> URLRequest {
		var request = viewRequest(path, query: query, sid: sid)
		request.httpMethod = method
		request.timeoutInterval = timeout
		for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
		request.setValue(controlPassword, forHTTPHeaderField: Self.controlHeader)
		if let json {
			request.httpBody = json
			if request.value(forHTTPHeaderField: "Content-Type") == nil {
				request.setValue("application/json", forHTTPHeaderField: "Content-Type")
			}
		}
		return request
	}

	/// `path` joined to the base. A leading slash is optional.
	func url(_ path: String, query: [URLQueryItem] = []) -> URL {
		let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
		let joined = trimmed.isEmpty ? base : base.appending(path: trimmed)
		return query.isEmpty ? joined : joined.appending(queryItems: query)
	}
}
