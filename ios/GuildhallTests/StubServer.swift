import Foundation

@testable import Guildhall

/// A fake guildhall server behind URLProtocol: no network, no real server.
///
/// Each test makes its own `StubServer` with its own made-up host, and the protocol
/// finds the server by host, so tests running in parallel never see each other's
/// requests.
final class StubServer: @unchecked Sendable {
	struct Reply: Sendable {
		var status: Int
		var headers: [String: String] = [:]
		/// Delivered as separate network reads, to exercise partial chunks.
		var chunks: [Data] = []
		var error: URLError?
		/// How long the server takes to answer, so two requests can be in flight at once.
		var delay: TimeInterval = 0
		/// Never answers; the request ends only when the app cancels it.
		var hangs = false

		static let hang = Reply(status: 0, hangs: true)

		/// Answered only once `hold` is released, so a test can see which requests are in
		/// flight together without timing them.
		var hold: Hold?
		func held(_ hold: Hold) -> Reply {
			var copy = self
			copy.hold = hold
			return copy
		}

		func after(_ seconds: TimeInterval) -> Reply {
			var copy = self
			copy.delay = seconds
			return copy
		}

		static func json(_ status: Int, _ body: String, headers: [String: String] = [:]) -> Reply {
			Reply(status: status, headers: headers.merging(["Content-Type": "application/json; charset=utf-8"]) { a, _ in a },
				chunks: [Data(body.utf8)])
		}
		static func html(_ status: Int) -> Reply {
			Reply(status: status, headers: ["Content-Type": "text/html; charset=utf-8"], chunks: [Data("<html>passcode</html>".utf8)])
		}
		static func signedIn(_ sid: String) -> Reply {
			Reply(status: 303, headers: ["Location": "/", "Set-Cookie": "gh_sid=\(sid); Path=/; HttpOnly; SameSite=Lax; Max-Age=31536000"])
		}
		static func failure(_ code: URLError.Code) -> Reply { Reply(status: 0, error: URLError(code)) }
	}

	/// Replies waiting for `release()`; after it, held replies answer at once.
	final class Hold: @unchecked Sendable {
		private let lock = NSLock()
		private var released = false
		private var pending: [@Sendable () -> Void] = []

		func whenReleased(_ answer: @escaping @Sendable () -> Void) {
			let now = lock.withLock { () -> Bool in
				if released { return true }
				pending.append(answer)
				return false
			}
			if now { answer() }
		}

		func release() {
			let waiting = lock.withLock { () -> [@Sendable () -> Void] in
				released = true
				defer { pending = [] }
				return pending
			}
			for answer in waiting { answer() }
		}
	}

	struct Seen: Sendable {
		let method: String
		let path: String
		let query: String?
		let headers: [String: String]
		let body: Data?
		let timeout: TimeInterval
		func header(_ name: String) -> String? {
			headers.first { $0.key.lowercased() == name.lowercased() }?.value
		}
		var bodyText: String { body.map { String(decoding: $0, as: UTF8.self) } ?? "" }
	}

	let host = "stub-\(UUID().uuidString.lowercased()).example.ts.net"
	var base: URL { URL(string: "http://\(host):4319")! }

	private let lock = NSLock()
	private var routes: [String: [Reply]] = [:]
	private var seen: [Seen] = []

	/// Answers by the whole request, before the queued routes; for a route whose answer
	/// depends on its query, such as a page of history by its cursor.
	var respond: (@Sendable (URLRequest) -> Reply?)?

	init() { StubProtocol.register(self) }
	deinit { StubProtocol.unregister(host) }

	/// Queues replies for `METHOD /path`; the last one repeats once the rest are used.
	func on(_ route: String, _ replies: Reply...) {
		lock.withLock { routes[route, default: []].append(contentsOf: replies) }
	}

	var requests: [Seen] { lock.withLock { seen } }
	func requests(_ route: String) -> [Seen] { requests.filter { "\($0.method) \($0.path)" == route } }

	fileprivate func reply(to request: URLRequest) -> Reply {
		let url = request.url!
		var body = request.httpBody
		if body == nil, let stream = request.httpBodyStream { body = Self.read(stream) }
		let entry = Seen(
			method: request.httpMethod ?? "GET", path: url.path.isEmpty ? "/" : url.path, query: url.query,
			headers: request.allHTTPHeaderFields ?? [:], body: body, timeout: request.timeoutInterval)
		return lock.withLock {
			seen.append(entry)
			if let answer = respond?(request) { return answer }
			let key = "\(entry.method) \(entry.path)"
			guard var queue = routes[key], let first = queue.first else { return .json(404, #"{"error":"no stub"}"#) }
			if queue.count > 1 {
				queue.removeFirst()
				routes[key] = queue
			}
			return first
		}
	}

	private static func read(_ stream: InputStream) -> Data {
		stream.open()
		defer { stream.close() }
		var data = Data()
		var buffer = [UInt8](repeating: 0, count: 4096)
		while stream.hasBytesAvailable {
			let n = stream.read(&buffer, maxLength: buffer.count)
			if n <= 0 { break }
			data.append(buffer, count: n)
		}
		return data
	}

	/// A URLSession that reaches only stub servers, configured as the app's is. One
	/// for the whole suite, as the app has one: servers are told apart by host.
	static func session() -> URLSession { shared }
	private static let shared = GuildhallAPI.makeSession { $0.protocolClasses = [StubProtocol.self] }

	/// An API for this server with an in-memory session id.
	///
	/// `confirmed` skips the view read that must precede the first control request
	/// to a new address (`GuildhallAPI.viewConfirmed`), for tests about something
	/// else; tests of that rule pass false.
	func api(
		passcode: String = "1234", control: String = "TEST-ONLY-control", sid: String? = nil, confirmed: Bool = true
	) -> (GuildhallAPI, MemorySidStore) {
		let store = MemorySidStore(sid)
		let client = APIClient(base: base, passcode: passcode, controlPassword: control)
		return (GuildhallAPI(client: client, store: store, session: Self.session(), viewConfirmed: confirmed), store)
	}
}

final class MemorySidStore: SidStore, @unchecked Sendable {
	private let lock = NSLock()
	private var value: String?
	init(_ value: String? = nil) { self.value = value }
	func load() -> String? { lock.withLock { value } }
	func save(_ sid: String?) { lock.withLock { value = sid } }
}

final class StubProtocol: URLProtocol, @unchecked Sendable {
	private static let lock = NSLock()
	nonisolated(unsafe) private static var servers: [String: Weak] = [:]
	private struct Weak { weak var server: StubServer? }

	static func register(_ server: StubServer) { lock.withLock { servers[server.host] = Weak(server: server) } }
	static func unregister(_ host: String) { lock.withLock { servers[host] = nil } }
	private static func server(for host: String?) -> StubServer? {
		guard let host else { return nil }
		return lock.withLock { servers[host]?.server }
	}

	override class func canInit(with request: URLRequest) -> Bool { server(for: request.url?.host) != nil }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

	override func startLoading() {
		guard let server = Self.server(for: request.url?.host) else {
			client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
			return
		}
		let reply = server.reply(to: request)
		if reply.hangs { return }
		if let hold = reply.hold {
			hold.whenReleased { self.answer(reply) }
		} else if reply.delay > 0 {
			DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay) { self.answer(reply) }
		} else {
			answer(reply)
		}
	}

	private func answer(_ reply: StubServer.Reply) {
		if let error = reply.error {
			client?.urlProtocol(self, didFailWithError: error)
			return
		}
		let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
		client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
		for chunk in reply.chunks { client?.urlProtocol(self, didLoad: chunk) }
		client?.urlProtocolDidFinishLoading(self)
	}

	override func stopLoading() {}
}
