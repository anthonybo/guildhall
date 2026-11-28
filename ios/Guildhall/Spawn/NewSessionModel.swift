import Foundation
import Observation

/// What the new-session sheet shows and does: the two lists, one start at a time, and
/// the wait for the new session to appear on the feed.
///
/// Kept apart from the view so the rules that matter — never two starts at once, never
/// a retried start, a 409 refreshes rather than fails, the 75 s give-up — are tested
/// without SwiftUI. The clock is injected for the give-up.
@MainActor
@Observable
final class NewSessionModel {
	enum Phase: Equatable {
		case loading
		case ready
		/// The project list could not be read, so there is nothing to show.
		case failed(String)
	}

	private(set) var phase: Phase = .loading
	private(set) var projects: [SpawnAPI.Project] = []
	private(set) var closed: [SpawnAPI.ClosedSession] = []
	/// Why the closed list is missing, said out loud. The browser once swallowed this and
	/// an old server's 404 looked exactly like having closed nothing (`web/newsession.ts`).
	private(set) var closedNote: String?
	/// Why the last start did not happen, or what happened instead.
	private(set) var notice: String?
	/// The start in flight. Every row is disabled while it is set: a second tap would
	/// open a second tab, and the first cannot be taken back.
	private(set) var sending: SpawnAPI.Request?
	private(set) var waiting: SpawnWait?
	/// What is starting, in words, for the progress screen.
	private(set) var waitingFor: String?
	/// Set when the 75 s ran out; the sheet shows it in place of the progress.
	private(set) var gaveUp: String?

	private let spawner: SpawnAPI
	private let now: () -> Date
	/// Between `pauseClock()` and `resumeClock()`, kept apart from `waiting` because the
	/// start's reply can land while the app is away (see `start`).
	@ObservationIgnored private var backgrounded = false

	init(spawner: SpawnAPI, now: @escaping () -> Date = Date.init) {
		self.spawner = spawner
		self.now = now
	}

	/// Reads both lists. Again after a 409, so the row that was already open drops out.
	///
	/// One after the other, not together: with a wrong password, two at once would both
	/// reach the server and spend two of its five tries. In order, the first refusal is
	/// latched in `GuildhallAPI` and the second never leaves the phone.
	func load() async {
		if projects.isEmpty && closed.isEmpty { phase = .loading }
		do {
			projects = try await spawner.projects()
		} catch {
			phase = .failed(Self.words(error))
			return
		}
		do {
			closed = try await spawner.closed()
			closedNote = nil
		} catch APIError.server(404, _) {
			closed = []
			closedNote = "This guildhall is older than the app. Restart it on the Mac to reopen closed sessions."
		} catch {
			closed = []
			closedNote = "Could not list closed sessions: \(Self.words(error))"
		}
		phase = .ready
	}

	/// Sends one start and, if the tab was made, begins waiting for its session.
	/// Ignored while another start is in flight or being waited for.
	func start(_ request: SpawnAPI.Request, label: String) async {
		guard sending == nil, waiting == nil else { return }
		sending = request
		notice = nil
		gaveUp = nil
		defer { sending = nil }
		do {
			let started = try await spawner.spawn(request)
			var wait = SpawnWait(started: started, since: now())
			// The reply landed in the background: `pauseClock()` found nothing to pause
			// when the app left, so pause now, or the time away counts and the first look
			// back judges the list from before the trip.
			if backgrounded { wait.pause(at: now()) }
			waiting = wait
			waitingFor = label
		} catch where SpawnAPI.isAlreadyOpen(error) {
			// Two phones, a stale list, or a tap that landed twice. The server already
			// refused the second writer; what is left is to show the list as it is now.
			notice = "\(SpawnAPI.alreadyOpenMessage) The list has been refreshed."
			await load()
		} catch APIError.timedOut {
			// Not evidence that nothing started: the tab may be on its way. Saying so is
			// what keeps a second tap from opening a second session.
			notice = "guildhall did not answer within 30 seconds. The session may still be starting, so look for it in the list before trying again."
		} catch {
			notice = Self.words(error)
		}
	}

	/// Looks for the new session in a feed snapshot. Returns its id once, when found;
	/// the sheet opens it. Call on every feed message and on a timer, so the give-up
	/// still happens when the feed is quiet.
	/// `receivedAt` is when `sessions` arrived (`SessionStore.receivedAt`).
	func observe(_ sessions: [Session], receivedAt: Date? = nil) -> SessionID? {
		guard let wait = waiting else { return nil }
		switch wait.check(sessions, now: now(), receivedAt: receivedAt) {
		case .waiting:
			return nil
		case .found(let session):
			// An id the app cannot route to would open nothing; keep waiting, and the
			// give-up says to look at the tab.
			guard let id = SessionID(session.id) else { return nil }
			waiting = nil
			return id
		case .gaveUp:
			waiting = nil
			gaveUp = "The session in \(wait.started.dir) has not come up, and is not waiting on a prompt either. Look at its tab in cmux."
			return nil
		}
	}

	/// The app went to the background, or came back: the give-up counts only time spent
	/// looking (see `SpawnWait`).
	func pauseClock() {
		backgrounded = true
		waiting?.pause(at: now())
	}

	func resumeClock() {
		backgrounded = false
		waiting?.resume(at: now())
	}

	/// The person's "Try again" after the lists could not be read. Clears the shared
	/// refusal latch first, so the tap reaches the server — before, a refused password
	/// or control being off was latched and every retry failed without being sent. Not
	/// for the reload after a 409: that is automatic, and must not resend a refusal.
	func retry() async {
		await spawner.api.retry()
		await load()
	}

	/// Stops waiting, e.g. the sheet was closed. The session still starts on the Mac;
	/// it appears in the list like any other.
	func stopWaiting() {
		waiting = nil
		waitingFor = nil
	}

	/// Back to the lists after a give-up.
	func dismissGaveUp() {
		gaveUp = nil
		waitingFor = nil
	}

	private static func words(_ error: Error) -> String {
		(error as? APIError)?.message ?? error.localizedDescription
	}
}
