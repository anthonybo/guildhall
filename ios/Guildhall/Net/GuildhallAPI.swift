import Foundation

/// Where the view session id is kept between launches.
protocol SidStore: Sendable {
	func load() -> String?
	func save(_ sid: String?)
}

/// The session id in the Keychain, one per computer and address.
///
/// Keyed by the address so a sid issued by one Mac is never sent to another: it is
/// a bearer credential for the first, and nothing the second has any business seeing.
/// Keyed by the computer as well, so removing a computer can remove every sid it had.
struct KeychainSidStore: SidStore {
	let keychain: Keychain
	let account: String

	init(computer: UUID, base: URL, keychain: Keychain) {
		self.keychain = keychain
		account = Self.prefix(computer) + base.absoluteString
	}

	/// Every account of `computer`'s starts with this.
	static func prefix(_ computer: UUID) -> String { "viewSession \(computer.uuidString) " }

	/// Where builds before computers kept the one sid, read once by the migration.
	static func legacyAccount(_ base: URL) -> String { "viewSession " + base.absoluteString }

	func load() -> String? { (try? keychain.read(account)) ?? nil }
	func save(_ sid: String?) { try? keychain.write(sid ?? "", for: account) }
}

/// Talks to one server with one set of credentials: signs in, sends, signs in again
/// once when the view session has gone, and stops on the first refused passcode and
/// the first control refusal until a person asks to try again.
///
/// An actor because the screen poll, a send and the session feed share it: they must
/// share one sid (so a re-sign-in is done once, not once per caller) and one control
/// latch (so a refusal seen by the poll also stops the send).
actor GuildhallAPI {
	let client: APIClient
	/// Internal, not private, so a test can see that every API shares `shared`.
	nonisolated let session: URLSession
	private let store: SidStore
	private var sid: String?
	private var signingIn: Task<String, Error>?
	/// Set by a wrong or locked passcode; every later sign-in fails with it without
	/// posting `/auth`, until `resetSignIn()`. Without it the feed, the terminal poll
	/// and the history poll each posted the same wrong code once: three of the five
	/// free tries spent on one passcode change on the Mac (API.md §0).
	private(set) var signInRefusal: APIError?
	/// Set by the first control refusal; every later control call fails with it
	/// without touching the network, until `resetControl()` (API.md §0.3).
	private(set) var controlRefusal: ControlRefusal?
	/// Whether the control password has been accepted since the last reset. Until it
	/// has, only one control request is in flight at a time: the latch above is only
	/// set when a reply lands, so without this every call already started (a key press
	/// overlapping a screen read, a history poll, an upload) went out with the same
	/// wrong password and one mistake cost two or three tries.
	private var controlAccepted = false
	private var controlProbing = false
	/// Keyed by a token so a canceled waiter can be found and woken alone (see `control`).
	private var controlWaiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
	private var nextWaiter: UInt64 = 0
	/// Whether this address has answered a view request as guildhall, with a sid,
	/// in this run. The passcode and control password are not keyed by address (the
	/// sid is), so a newly typed address gets them; this at least keeps the control
	/// password away from something that does not answer `/api/sessions` with JSON.
	/// It does not stop a server built to impersonate guildhall: that one already
	/// had the passcode from `/auth`.
	private(set) var viewConfirmed: Bool

	/// `viewConfirmed` is for tests whose subject is something else, so their stub
	/// does not have to answer the confirming read; the app never passes it.
	init(client: APIClient, store: SidStore, session: URLSession = GuildhallAPI.shared, viewConfirmed: Bool = false) {
		self.client = client
		self.store = store
		self.session = session
		self.viewConfirmed = viewConfirmed
		sid = store.load()
	}

	/// One session for every API. A new `GuildhallAPI` is made on every settings
	/// change and every Test connection, and a URLSession with a delegate is never
	/// freed until invalidated, so one each leaked. `NoRedirects` keeps no state, and
	/// the configuration keeps no cookies or cache, so sharing it shares nothing.
	static let shared = makeSession()

	/// A session that never follows redirects and never keeps cookies.
	///
	/// No redirects: `POST /auth` answers 303 with the sid in `Set-Cookie`, and
	/// following it would hand back the page at `/` with the header gone (API.md §0.1).
	/// No cookies: the sid travels only as the Bearer header, so there is one copy of
	/// it, in the Keychain, rather than a second in a cookie jar.
	static func makeSession(_ configure: (URLSessionConfiguration) -> Void = { _ in }) -> URLSession {
		let config = URLSessionConfiguration.ephemeral
		config.httpShouldSetCookies = false
		config.httpCookieAcceptPolicy = .never
		config.urlCache = nil
		configure(config)
		return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
	}

	// MARK: signing in

	/// Exchanges the passcode for a session id and stores it (API.md §0.1). Never
	/// retried: a wrong code counts against five free tries.
	@discardableResult
	func signIn() async throws -> String {
		if let signInRefusal { throw signInRefusal }
		if let signingIn { return try await signingIn.value }
		let task = Task { try await self.postAuth() }
		signingIn = task
		defer { signingIn = nil }
		let fresh: String
		do { fresh = try await task.value } catch let error as APIError {
			if error == .wrongPasscode || error == .passcodeLocked { signInRefusal = error }
			throw error
		}
		sid = fresh
		store.save(fresh)
		return fresh
	}

	private func postAuth() async throws -> String {
		guard !client.passcode.isEmpty else { throw APIError.notConfigured("Enter the passcode in Settings.") }
		let reply = try await perform(client.authRequest())
		switch reply.status {
		case 401: throw APIError.wrongPasscode
		case 429: throw APIError.passcodeLocked
		case 200..<400:
			guard let sid = Self.sid(fromSetCookie: reply.header("set-cookie")) else {
				throw APIError.badResponse("signed in, but no session id came back")
			}
			return sid
		default: throw APIError.server(status: reply.status, message: reply.errorText)
		}
	}

	/// `gh_sid=<sid>; Path=/; …` to `<sid>`. Several cookies may be folded into one
	/// header with commas, so the match is on the name, not on position.
	static func sid(fromSetCookie header: String?) -> String? {
		guard let header, let range = header.range(of: "gh_sid=") else { return nil }
		let rest = header[range.upperBound...]
		let value = rest.prefix { $0 != ";" && $0 != "," && !$0.isWhitespace }
		return value.isEmpty ? nil : (String(value).removingPercentEncoding ?? String(value))
	}

	/// Forgets the stored session, so the next request signs in again.
	func forgetSession() {
		sid = nil
		store.save(nil)
	}

	/// Lets control traffic through again: the person pressed Try again, or changed
	/// something. The next control request is again the only one in flight until it
	/// is accepted, so a reset costs at most one try however many callers are waiting.
	func resetControl() {
		controlRefusal = nil
		controlAccepted = false
	}

	/// Lets `/auth` be tried again after a wrong or locked passcode. Costs one try.
	func resetSignIn() { signInRefusal = nil }

	/// What a person's "Try again" means: both latches cleared, one request each.
	func retry() {
		resetSignIn()
		resetControl()
	}

	// MARK: sending

	/// A view-gated request. A 401 HTML means the session id is no longer valid (the
	/// passcode was changed on the Mac, API.md §0.1): sign in once and try once more.
	func view(_ path: String, query: [URLQueryItem] = []) async throws -> APIResponse {
		let reply = try await withSession { sid in self.client.viewRequest(path, query: query, sid: sid) }
		if path == Self.confirmPath, reply.status == 200, reply.isJSON { viewConfirmed = true }
		return reply
	}

	/// The read that proves an address is guildhall and knows this phone's sid.
	static let confirmPath = "/api/sessions"

	/// A control route. Refuses at once while a refusal is latched; latches the first
	/// 401/403/429 that came from the control gate. Never retries a control refusal.
	func control(
		_ path: String, query: [URLQueryItem] = [], method: String = "GET", json: Data? = nil,
		timeout: TimeInterval = APIClient.defaultTimeout, headers: [String: String] = [:]
	) async throws -> APIResponse {
		while true {
			if let controlRefusal { throw APIError.control(controlRefusal) }
			guard !client.controlPassword.isEmpty else {
				throw APIError.notConfigured("Enter the control password in Settings.")
			}
			if controlAccepted { break }
			if controlProbing {
				// Wait for the one request in flight, then look at the latch again.
				//
				// Cancelable: a plain continuation ignores cancellation, so the terminal's
				// 20 s key and 35 s send deadlines (a task group that cancels the loser)
				// could not end a call queued here until the probe itself came back.
				let token = nextWaiter
				nextWaiter += 1
				await withTaskCancellationHandler {
					await withCheckedContinuation { waiter in
						if Task.isCancelled { waiter.resume() } else { controlWaiters[token] = waiter }
					}
				} onCancel: {
					Task { await self.wakeCanceled(token) }
				}
				// Thrown, not looped: a canceled waiter that went round again could become
				// the next probe and send the password for a caller that has given up.
				try Task.checkCancellation()
				continue
			}
			controlProbing = true
			defer {
				controlProbing = false
				let waiters = controlWaiters.values
				controlWaiters = [:]
				for waiter in waiters { waiter.resume() }
			}
			if !viewConfirmed {
				let reply = try await view(Self.confirmPath)
				guard viewConfirmed else {
					throw APIError.server(status: reply.status, message: "this address did not answer as guildhall, so the control password was not sent")
				}
			}
			let reply = try await sendControl(path, query: query, method: method, json: json, timeout: timeout, headers: headers)
			// Past the gate's password check: 503 is checked before the password, and
			// 5xx may be a handler that threw before the gate ran (API.md §0.3).
			if reply.status < 500 { controlAccepted = true }
			return try Self.unlessCmuxDown(reply)
		}
		return try Self.unlessCmuxDown(
			try await sendControl(path, query: query, method: method, json: json, timeout: timeout, headers: headers))
	}

	/// A waiter's task was canceled: wake it, if the probe has not already.
	private func wakeCanceled(_ token: UInt64) {
		controlWaiters.removeValue(forKey: token)?.resume()
	}

	/// Sends one control request and latches a refusal.
	private func sendControl(
		_ path: String, query: [URLQueryItem], method: String, json: Data?, timeout: TimeInterval, headers: [String: String]
	) async throws -> APIResponse {
		let reply = try await withSession { sid in
			self.client.controlRequest(path, query: query, method: method, json: json, sid: sid, timeout: timeout, headers: headers)
		}
		if let refusal = reply.controlRefusal {
			controlRefusal = refusal
			controlAccepted = false
			throw APIError.control(refusal)
		}
		return reply
	}

	/// A control route whose answer stays open, read as it arrives (the desktop film).
	/// `proof` is a small control route: until the password has been accepted, that one is
	/// asked first, through `control`, so one wrong password still costs one try.
	func controlStream(_ path: String, query: [URLQueryItem], proof: String, silence: TimeInterval) async throws -> ByteStream {
		if let controlRefusal { throw APIError.control(controlRefusal) }
		if !controlAccepted { _ = try await control(proof) }
		var retried = false
		while true {
			let sid = try await currentSid()
			// The timeout is the longest silence, not the length of the answer.
			let request = client.controlRequest(path, query: query, sid: sid, timeout: silence)
			let stream: ByteStream
			do { stream = try await ByteStream.open(request, on: session) } catch { throw APIError.from(transport: error) }
			if stream.response.statusCode == 200 { return stream }
			var body = Data()
			do { for try await chunk in stream.chunks { body.append(chunk) } } catch { throw APIError.from(transport: error) }
			let reply = APIResponse(stream.response, data: body)
			if reply.status == 401, reply.isHTML {
				if retried { throw APIError.signedOut }
				retried = true
				try await expire(sid)
				continue
			}
			if let refusal = reply.controlRefusal {
				controlRefusal = refusal
				controlAccepted = false
				throw APIError.control(refusal)
			}
			throw APIError.server(status: reply.status, message: reply.errorText)
		}
	}

	private static func unlessCmuxDown(_ reply: APIResponse) throws -> APIResponse {
		if reply.status == 503 { throw APIError.cmuxUnavailable(reply.errorText ?? "the Mac cannot drive cmux") }
		return reply
	}

	/// The bytes of `/api/stream`, signed in. Its 401 is handled like any view route's.
	func stream() async throws -> URLSession.AsyncBytes {
		var retried = false
		while true {
			let sid = try await currentSid()
			var request = client.viewRequest("/api/stream", sid: sid)
			request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
			// The feed is open for as long as the app is; the watchdog in SessionFeed
			// notices a dead one, not this.
			request.timeoutInterval = 24 * 3600
			let bytes: URLSession.AsyncBytes
			let response: URLResponse
			do { (bytes, response) = try await session.bytes(for: request) } catch { throw APIError.from(transport: error) }
			guard let http = response as? HTTPURLResponse else { throw APIError.badResponse("not HTTP") }
			if http.statusCode == 200 {
				if http.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("text/event-stream") ?? false { viewConfirmed = true }
				return bytes
			}
			bytes.task.cancel()
			let isHTML = http.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("text/html") ?? false
			if http.statusCode == 401, isHTML, !retried {
				retried = true
				try await expire(sid)
				continue
			}
			throw http.statusCode == 401 ? APIError.signedOut : APIError.server(status: http.statusCode, message: nil)
		}
	}

	private func currentSid() async throws -> String {
		if let sid { return sid }
		return try await signIn()
	}

	/// Drops `used` if it is still the current one, then signs in. When two requests
	/// fail together, the second finds the sid already replaced and only retries.
	private func expire(_ used: String) async throws {
		if sid == used {
			sid = nil
			store.save(nil)
		}
		_ = try await currentSid()
	}

	private func withSession(_ build: @Sendable (String) -> URLRequest) async throws -> APIResponse {
		let first = try await currentSid()
		let reply = try await perform(build(first))
		guard reply.status == 401, reply.isHTML else { return reply }
		try await expire(first)
		let again = try await perform(build(try await currentSid()))
		if again.status == 401, again.isHTML { throw APIError.signedOut }
		return again
	}

	private func perform(_ request: URLRequest) async throws -> APIResponse {
		let data: Data
		let response: URLResponse
		do { (data, response) = try await session.data(for: request) } catch { throw APIError.from(transport: error) }
		guard let http = response as? HTTPURLResponse else { throw APIError.badResponse("not HTTP") }
		return APIResponse(http, data: data)
	}
}

/// Hands every redirect back to the caller instead of following it.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
	func urlSession(
		_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
		newRequest request: URLRequest
	) async -> URLRequest? { nil }
}
