import Foundation
import Observation

/// How the live list is getting its data, in terms the banner can show.
enum FeedStatus: Equatable, Sendable {
	/// No address or no passcode yet.
	case notConfigured
	case connecting
	/// The stream is open and has delivered.
	case live
	/// The stream would not stay open; the list is polled instead (still current).
	case polling
	/// The server is not answering; the last data stays on screen and it keeps trying.
	case offline
	/// The app is in the background, so nothing is sent.
	case paused
	/// Stopped until the person changes something: a wrong passcode, a lockout, iOS
	/// refusing the address. Retrying by itself would burn passcode tries.
	case stopped(APIError)
}

/// The live session list: one stream, its reconnects, and its fallback to polling.
///
/// Main-actor and observable so SwiftUI reads it directly. The network work happens
/// in `GuildhallAPI` and `StreamReader`; this only decides what to do next and keeps
/// what came back.
@MainActor
@Observable
final class SessionStore {
	private(set) var sessions: [Session] = []
	private(set) var status: FeedStatus = .notConfigured
	/// The last thing that went wrong, kept after recovery is attempted so the banner
	/// can say why it is reconnecting.
	private(set) var lastError: String?
	/// When the current `sessions` arrived on this phone. Ages are `stale` plus the
	/// time since this, because the feed may go 30 s between pushes (API.md §2).
	private(set) var receivedAt: Date?
	private(set) var serverVersion: String?

	/// The connection to the configured server, shared with the terminal screen's
	/// `ControlAPI` so both use one session id and one control-refusal latch.
	private(set) var api: GuildhallAPI?
	/// The computer and credentials the feed is reading.
	private(set) var connection: Connection?
	var client: APIClient? { connection?.client }

	/// What the terminal screen talks to the server with, or nil until configured.
	var control: ControlAPI? { api.map(ControlAPI.init) }

	private let makeAPI: @MainActor (Connection) -> GuildhallAPI
	private var loop: Task<Void, Never>?
	private var active = true

	/// For tests: a new API per configuration, whatever the computer.
	init(makeAPI: @escaping @MainActor (APIClient) -> GuildhallAPI) {
		self.makeAPI = { makeAPI($0.client) }
	}

	/// The app's: the computer's API from `connections`, shared with every other screen
	/// that talks to the same computer, so they share its sid and its control latch.
	init(connections: Connections) {
		makeAPI = { connections.api($0) }
	}

	/// The computer tests configure, when they configure by client alone.
	static let testComputer = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

	func configure(_ client: APIClient?) {
		configure(connection: client.map { Connection(computer: Self.testComputer, client: $0) })
	}

	/// Points the store at a computer. Called whenever the list is shown, so the same
	/// settings are a no-op, and changed ones — or another computer — start over: the old
	/// loop is canceled before the new one starts, so nothing more is read from the
	/// computer switched away from.
	///
	/// Deliberately not called on every keystroke in Settings: a half-typed passcode
	/// sent to `/auth` is a failed try, and five of those lock the phone out.
	func configure(connection: Connection?) {
		guard connection != self.connection else { return }
		self.connection = connection
		loop?.cancel()
		loop = nil
		serverVersion = nil
		sessions = []
		receivedAt = nil
		lastError = nil
		guard let connection, !connection.client.passcode.isEmpty else {
			api = nil
			status = .notConfigured
			return
		}
		api = makeAPI(connection)
		// New settings are a new start: a `.stopped` left by the old ones (a wrong
		// passcode) would otherwise survive a change made in the background, and
		// `setActive(true)` does not restart a stopped feed. `start()` replaces this
		// with `.connecting` when in the foreground.
		status = .paused
		start()
	}

	/// The app went to the background or came back. Backgrounded, nothing is sent
	/// (iOS would suspend the stream anyway, and a phone should not keep its radio up
	/// for a list nobody is looking at); back, it reconnects at once (API.md §2).
	func setActive(_ isActive: Bool) {
		guard isActive != active else { return }
		active = isActive
		if isActive {
			// Anything but a stop restarts. Testing for `.paused` alone missed a feed
			// whose canceled request had already overwritten it, which then never came
			// back from the background.
			if case .stopped = status {} else { start() }
		} else if api != nil {
			loop?.cancel()
			loop = nil
			if case .stopped = status {} else { status = .paused }
		}
	}

	/// Pull to refresh: one fetch now. When stopped, this is the person asking to try
	/// again, so the feed restarts.
	func refresh() async {
		guard let api else { return }
		if case .stopped = status {
			start(retrying: true)
			return
		}
		// Settings may change while the fetch is out, and nothing cancels a refresh:
		// without the `===` checks the old server's list (or its wrong-passcode stop)
		// landed in the new server's feed.
		do {
			let snapshot = try await fetch(api)
			if Task.isCancelled { return }
			guard api === self.api else { return }
			apply(snapshot, live: false)
			// The Mac answered, so the backoff the loop is sleeping through is wrong:
			// reconnect now rather than leave "Can't reach the Mac" over fresh data.
			if status == .offline { start() }
		} catch let error as APIError {
			if !Task.isCancelled, api === self.api { note(error) }
		} catch {}
	}

	/// Starts over with the current settings, e.g. from a Retry button. A person
	/// asking is the one thing that may spend another passcode try.
	func reconnect() {
		guard api != nil else { return }
		start(retrying: true)
	}

	private func start(retrying: Bool = false) {
		guard let api, active else { return }
		loop?.cancel()
		status = .connecting
		loop = Task { [weak self] in
			if retrying { await api.resetSignIn() }
			await self?.run(api)
		}
	}

	/// The feed's loop. Every `await` here can come back after the loop was
	/// canceled (backgrounded, or settings changed), and what comes back then is the
	/// cancellation itself, which iOS reports as "unreachable: cancelled". So nothing
	/// after an await touches state once `Task.isCancelled`: whatever canceled the loop has
	/// already set the status it means, and overwriting `.paused` with `.offline` is
	/// what left the feed dead after a trip to the background.
	private func run(_ api: GuildhallAPI) async {
		var policy = ReconnectPolicy()
		let clock = ContinuousClock()
		var lastAttempt: ContinuousClock.Instant?
		while !Task.isCancelled {
			if policy.shouldOpenStream(sinceLastAttempt: lastAttempt.map { clock.now - $0 }) {
				lastAttempt = clock.now
				// Offline stays offline until something answers: reopening the stream is
				// the next attempt, not news, and saying "connecting" here hid the
				// offline banner the moment it appeared.
				if !policy.polling, status != .offline { status = .connecting }
				do {
					let bytes = try await api.stream()
					try await StreamReader.read(bytes) { [weak self] snapshot in
						await self?.applyUnlessCancelled(snapshot)
					}
				} catch let error as APIError {
					if Task.isCancelled { return }
					if stop(on: error) { return }
				} catch {}
				if Task.isCancelled { return }
				// `apply` set `.live` if this stream delivered anything.
				policy.streamEnded(delivered: status == .live)
				if status != .offline { status = policy.polling ? .polling : .connecting }
			}
			try? await Task.sleep(for: policy.wait)
			if Task.isCancelled { return }
			do {
				let snapshot = try await fetch(api)
				if Task.isCancelled { return }
				apply(snapshot, live: false)
				policy.probeAnswered()
				status = policy.polling ? .polling : .connecting
			} catch let error as APIError {
				if Task.isCancelled { return }
				if stop(on: error) { return }
				policy.probeFailed()
				status = .offline
			} catch {
				if Task.isCancelled { return }
				policy.probeFailed()
				status = .offline
			}
		}
	}

	private func fetch(_ api: GuildhallAPI) async throws -> SessionsSnapshot {
		let reply = try await api.view("/api/sessions")
		guard reply.status == 200 else { throw APIError.server(status: reply.status, message: reply.errorText) }
		return try SessionsSnapshot.decode(reply.data)
	}

	/// Keeps a snapshot. Every message is the whole list, so it replaces, never merges.
	func apply(_ snapshot: SessionsSnapshot, live: Bool) {
		sessions = snapshot.sessions
		receivedAt = Date()
		serverVersion = snapshot.version
		lastError = nil
		if live { status = .live }
	}

	/// A stream message, checked for cancellation on the main actor so a message
	/// already in flight when the app went to the background cannot set `.live`.
	private func applyUnlessCancelled(_ snapshot: SessionsSnapshot) {
		guard !Task.isCancelled else { return }
		apply(snapshot, live: true)
	}

	/// Records `error`; returns true when it needs a person, after which the loop ends.
	private func stop(on error: APIError) -> Bool {
		note(error)
		guard error.needsPerson else { return false }
		status = .stopped(error)
		return true
	}

	private func note(_ error: APIError) {
		lastError = error.message
		if error.needsPerson { status = .stopped(error) }
	}
}
