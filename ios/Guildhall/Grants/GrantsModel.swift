import Foundation
import Observation

/// The control requests screen without its views: the list as last read, polling it,
/// and approving, denying and revoking. Testable against a stub server.
///
/// The rules, each from API.md §9 and §0.3:
///
/// - Read every 5 s, the browser's rate, and only while the screen is on top AND the
///   app is in front. A request waits 5 minutes on the Mac, so 5 s is quick enough to
///   catch it and nobody needs it read in the background.
/// - Never two reads at once.
/// - Any refusal of the control password stops it until the person acts: every request
///   with a wrong password burns one of five tries. The refusal is latched in the shared
///   `GuildhallAPI`, so the terminal and the history stop with it.
/// - Approve sends the duration chosen here, which starts as what the computer asked for.
@MainActor @Observable
final class GrantsModel {
	enum Status: Equatable {
		case loading
		case live
		/// The last read failed; still polling, with backoff. What was read stays up.
		case trouble(String)
		/// A refusal: polling has stopped until `resume()`.
		case stopped(String)
	}

	private(set) var list = GrantList(pending: [], active: [])
	private(set) var status: Status = .loading
	/// When `list` was read, to age the requests between reads.
	private(set) var readAt = Date()
	/// Ids with an approve, deny or revoke in flight, so their buttons are off.
	private(set) var working: Set<String> = []
	/// The last approve, deny or revoke that failed, in the server's words.
	var actionError: String?
	/// The duration picked for each pending request; missing means what it asked for.
	private var chosen: [String: Int] = [:]

	let api: GrantsAPI
	private let sleep: @Sendable (Duration) async throws -> Void
	private var loop: Task<Void, Never>?
	private var reading = false
	private var failures = 0
	private var visible = false
	private var active = true

	/// The browser's tick for this list (API.md §9.3).
	static let interval: Duration = .seconds(5)
	/// This model's tick: `interval` on the Control requests screen, slower for the home
	/// screen's banner (`GrantsWatcher.interval`).
	let interval: Duration

	init(api: GrantsAPI, interval: Duration = GrantsModel.interval,
	     sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
		self.api = api
		self.interval = interval
		self.sleep = sleep
	}

	var halted: Bool {
		if case .stopped = status { return true }
		return false
	}

	/// Whether a poll loop is running now.
	var polling: Bool { loop != nil }

	// MARK: Choosing

	func minutes(for request: PendingGrant) -> Int { chosen[request.id] ?? request.minutes }

	func choose(_ minutes: Int, for request: PendingGrant) {
		guard GrantsAPI.durations.contains(minutes) else { return }
		chosen[request.id] = minutes
	}

	// MARK: Polling

	/// The screen came on top, or went away under another one or back.
	func setVisible(_ visible: Bool) {
		self.visible = visible
		follow()
	}

	/// The app came to the front or left it.
	func setActive(_ active: Bool) {
		self.active = active
		follow()
	}

	private func follow() {
		if visible && active { start(clearingRefusal: false) } else { stop() }
	}

	private func start(clearingRefusal: Bool) {
		guard loop == nil, !halted else { return }
		let sleep = self.sleep
		let api = self.api
		loop = Task { [weak self] in
			// Only `resume()` passes true: the person asked, so one request goes out.
			if clearingRefusal { await api.api.retry() }
			while !Task.isCancelled {
				guard let delay = await self?.tick() else { return }
				try? await sleep(delay)
			}
		}
	}

	private func tick() async -> Duration? {
		guard !halted else { return nil }
		await refresh()
		if halted { return nil }
		return failures > 0 ? failureBackoff(failures) : interval
	}

	func stop() {
		loop?.cancel()
		loop = nil
	}

	/// After a refusal, once the person has done something about it. Never automatic.
	func resume() {
		guard halted else { return }
		status = .loading
		failures = 0
		actionError = nil
		if visible && active { start(clearingRefusal: true) }
	}

	/// Polls again after a refusal that someone has since dealt with elsewhere: Try again
	/// on Control requests (which sent the one request itself), or the terminal's. Clears
	/// nothing, so a wrong password is never retried from here — `resume()` is the only
	/// thing that does that. The shared API's latch alone already keeps a call off the
	/// network (mutation-checked: without the check below no request leaves either); the
	/// check spares the screen a "loading" flash that would end in the same refusal.
	func rearm() async {
		guard halted else { return }
		let api = self.api.api
		guard await api.controlRefusal == nil, await api.signInRefusal == nil, halted else { return }
		status = .loading
		failures = 0
		follow()
	}

	/// Reads the list once.
	func refresh() async {
		guard !reading, !halted else { return }
		reading = true
		defer { reading = false }
		do {
			let fresh = try await api.list()
			// Assigned only when it changed, so an idle screen does not redraw every 5 s.
			if fresh != list { list = fresh }
			readAt = Date()
			status = .live
			failures = 0
			let waiting = Set(fresh.pending.map(\.id))
			chosen = chosen.filter { waiting.contains($0.key) }
		} catch {
			if Task.isCancelled { return }
			if let e = error as? APIError, e.needsPerson {
				stopWith(e.message)
				return
			}
			failures += 1
			status = .trouble(Self.words(error))
		}
	}

	// MARK: Acting

	func approve(_ request: PendingGrant) async {
		let minutes = minutes(for: request)
		await act(request.id) { try await $0.approve(id: request.id, minutes: minutes) }
	}

	func deny(_ request: PendingGrant) async {
		await act(request.id) { try await $0.deny(id: request.id) }
	}

	func revoke(_ grant: ActiveGrant) async {
		await act(grant.id) { try await $0.revoke(id: grant.id) }
	}

	/// One action, never retried, then a fresh read so the list shows what it did.
	private func act(_ id: String, _ op: @Sendable (GrantsAPI) async throws -> Void) async {
		guard !working.contains(id), !halted else { return }
		working.insert(id)
		actionError = nil
		do {
			try await op(api)
		} catch {
			working.remove(id)
			if let e = error as? APIError, e.needsPerson {
				stopWith(e.message)
				return
			}
			actionError = Self.words(error)
			await refresh()
			return
		}
		// Gone from where it was at once: the read below is skipped when a poll is already
		// in the air, and until the next one the row would sit there with its buttons back
		// on, inviting a second Approve that can only be a 404.
		list.pending.removeAll { $0.id == id }
		list.active.removeAll { $0.id == id }
		working.remove(id)
		await refresh()
	}

	/// Ends polling until `resume()`. A refused password is never sent again on a timer.
	private func stopWith(_ message: String) {
		status = .stopped(message)
		stop()
	}

	/// The server's own words where it sent some (API.md §9: "no such request", "too
	/// many grants at once, revoke one"), with what a 404 means here.
	static func words(_ error: Error) -> String {
		guard let e = error as? APIError else { return error.localizedDescription }
		if case .server(let status, let message?) = e {
			let said = message.prefix(1).uppercased() + message.dropFirst()
			return status == 404 ? "\(said): it expired, or was already answered." : said
		}
		return e.message
	}

	// MARK: Clocks

	/// How long a request has waited, as of `now`.
	func waited(_ request: PendingGrant, at now: Date) -> TimeInterval {
		request.ageMs / 1000 + max(0, now.timeIntervalSince(readAt))
	}

	/// "40 s", "3 min", "1 h 5 min".
	static func span(_ seconds: TimeInterval) -> String {
		let s = max(0, Int(seconds))
		if s < 60 { return "\(s) s" }
		let m = s / 60
		if m < 60 { return "\(m) min" }
		return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
	}

	/// The choice's words: "15 min", "1 h", "8 h".
	static func label(minutes: Int) -> String { span(TimeInterval(minutes * 60)) }
}
