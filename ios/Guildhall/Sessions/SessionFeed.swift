import Foundation

/// When to reopen the stream, when to probe, and when to give up on the stream and
/// poll instead. Pure, so the schedule can be tested without waiting for it.
///
/// The browser's schedule (API.md §2, `web/app.ts:224-297`): after a failure wait 1 s,
/// doubling to 30 s, and probe `/api/sessions`; an answer means the Mac is awake, so
/// reopen the stream and start the delay over. Added here: a stream that keeps
/// failing while the probe keeps answering means something between the phone and the
/// Mac will not carry a long-lived response, so poll, and try the stream again now
/// and then in case that changed.
struct ReconnectPolicy: Sendable {
	static let firstDelay: Duration = .seconds(1)
	static let maxDelay: Duration = .seconds(30)
	/// Streams in a row that ended without delivering a message before polling.
	static let failuresBeforePolling = 3
	/// While polling: how often. The server only recomputes every 2 s, and the feed
	/// would push at most that often; 5 s is close to live at a fraction of the cost.
	static let pollInterval: Duration = .seconds(5)
	/// While polling: how often to try the stream again.
	static let streamRetryInterval: Duration = .seconds(120)

	private(set) var delay: Duration = firstDelay
	private(set) var streamFailures = 0
	/// A stream ended and the probe after it has not answered yet.
	private var streamUnjudged = false

	var polling: Bool { streamFailures >= Self.failuresBeforePolling }

	/// A stream ended. One that `delivered` a message proves streams work here, and
	/// is never judged: marking it as well counted every healthy stream that later
	/// dropped as a failure once the next probe answered, so three ordinary network
	/// changes put a working feed into polling.
	///
	/// One that delivered nothing counts against streams only once the probe after it
	/// answers: a stream that failed because the Mac was down is not evidence that
	/// streams do not get through, and counting those dropped a 3 s server restart
	/// into polling for two minutes.
	mutating func streamEnded(delivered: Bool) {
		if delivered {
			streamFailures = 0
			streamUnjudged = false
			delay = Self.firstDelay
		} else {
			streamUnjudged = true
		}
	}

	/// The server answered a probe: it is awake, so the next wait is short again, and
	/// a stream that just ended failed with the server up.
	mutating func probeAnswered() {
		delay = Self.firstDelay
		if streamUnjudged { streamFailures += 1 }
		streamUnjudged = false
	}

	/// No answer: wait longer next time, and do not blame the stream.
	mutating func probeFailed() {
		delay = min(delay * 2, Self.maxDelay)
		streamUnjudged = false
	}

	/// How long to wait before the next probe or poll.
	var wait: Duration { polling ? max(delay, Self.pollInterval) : delay }

	/// Whether to open the stream now, given how long ago the last attempt was.
	func shouldOpenStream(sinceLastAttempt: Duration?) -> Bool {
		guard polling, let since = sinceLastAttempt else { return true }
		return since >= Self.streamRetryInterval
	}
}

/// Reads one open stream until it ends, handing each snapshot to `deliver`.
///
/// A watchdog ends it when nothing at all — no message, no ping — has arrived for
/// `silence`: the server pings every 25 s (API.md §2), so a minute of nothing means
/// the connection died without saying so, which a phone changing networks does.
enum StreamReader {
	static let silence: Duration = .seconds(60)

	static func read(
		_ bytes: URLSession.AsyncBytes, silence: Duration = StreamReader.silence,
		deliver: @escaping @Sendable (SessionsSnapshot) async -> Void
	) async throws {
		let clock = ContinuousClock()
		let heard = Heard(clock.now)
		let task = bytes.task
		// The watchdog holds only the data task, which it cancels; that ends the read
		// below with an error, which is then reported as the silence it was.
		let watchdog = Task {
			while !Task.isCancelled {
				try? await Task.sleep(for: .seconds(1))
				if clock.now - heard.get() > silence {
					heard.timedOut()
					task.cancel()
					return
				}
			}
		}
		defer {
			watchdog.cancel()
			task.cancel()
		}
		var parser = SSEParser()
		do {
			for try await byte in bytes {
				guard let event = parser.feed(byte) else { continue }
				heard.set(clock.now)
				if case .message(let text) = event {
					// A message that does not decode is skipped, not fatal: the next one
					// is a whole new snapshot anyway.
					if let snapshot = try? SessionsSnapshot.decode(Data(text.utf8)) { await deliver(snapshot) }
				}
			}
		} catch {
			throw heard.didTimeOut ? APIError.timedOut : APIError.from(transport: error)
		}
		if heard.didTimeOut { throw APIError.timedOut }
	}
}

/// The last time the stream said anything, shared between its reader and watchdog.
private final class Heard: @unchecked Sendable {
	private let lock = NSLock()
	private var value: ContinuousClock.Instant
	private var expired = false
	init(_ value: ContinuousClock.Instant) { self.value = value }
	func set(_ new: ContinuousClock.Instant) { lock.withLock { value = new } }
	func get() -> ContinuousClock.Instant { lock.withLock { value } }
	func timedOut() { lock.withLock { expired = true } }
	var didTimeOut: Bool { lock.withLock { expired } }
}
