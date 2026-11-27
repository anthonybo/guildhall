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
	private(set) var client: APIClient?

	/// What the terminal screen talks to the server with, or nil until configured.
	var control: ControlAPI? { api.map(ControlAPI.init) }

	private let makeAPI: @MainActor (APIClient) -> GuildhallAPI
	private var loop: Task<Void, Never>?
	private var active = true

	init(makeAPI: @escaping @MainActor (APIClient) -> GuildhallAPI = { client in
		GuildhallAPI(client: client, store: KeychainSidStore(base: client.base))
	}) {
		self.makeAPI = makeAPI
	}

	/// Points the store at a server. Called whenever the list is shown, so the same
	/// settings are a no-op and changed ones start over with the new credentials.
	///
	/// Deliberately not called on every keystroke in Settings: a half-typed passcode
	/// sent to `/auth` is a failed try, and five of those lock the phone out.
	func configure(_ client: APIClient?) {
		guard client != self.client else { return }
		self.client = client
		loop?.cancel()
		sessions = []
		receivedAt = nil
		lastError = nil
		guard let client, !client.passcode.isEmpty else {
			api = nil
			status = .notConfigured
			return
		}
		api = makeAPI(client)
		start()
	}

	/// The app went to the background or came back. Backgrounded, nothing is sent
	/// (iOS would suspend the stream anyway, and a phone should not keep its radio up
	/// for a list nobody is looking at); back, it reconnects at once (API.md §2).
	func setActive(_ isActive: Bool) {
		guard isActive != active else { return }
		active = isActive
		if isActive {
			if status == .paused { start() }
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
			start()
			return
		}
		do { try await poll(api) } catch let error as APIError { note(error) } catch {}
	}

	/// Starts over with the current settings, e.g. from a Retry button.
	func reconnect() {
		guard api != nil else { return }
		start()
	}

	private func start() {
		guard let api, active else { return }
		loop?.cancel()
		status = .connecting
		loop = Task { [weak self] in await self?.run(api) }
	}

	private func run(_ api: GuildhallAPI) async {
		var policy = ReconnectPolicy()
		let clock = ContinuousClock()
		var lastAttempt: ContinuousClock.Instant?
		while !Task.isCancelled {
			if policy.shouldOpenStream(sinceLastAttempt: lastAttempt.map { clock.now - $0 }) {
				lastAttempt = clock.now
				if !policy.polling { status = .connecting }
				do {
					let bytes = try await api.stream()
					try await StreamReader.read(bytes) { [weak self] snapshot in
						await self?.apply(snapshot, live: true)
					}
				} catch let error as APIError {
					if stop(on: error) { return }
				} catch {}
				// `apply` reset the count if this stream delivered anything.
				if status == .live { policy.streamDelivered() }
				policy.streamEnded()
				if Task.isCancelled { return }
				status = policy.polling ? .polling : .connecting
			}
			if Task.isCancelled { return }
			try? await Task.sleep(for: policy.wait)
			if Task.isCancelled { return }
			do {
				try await poll(api)
				policy.probeAnswered()
				if policy.polling { status = .polling }
			} catch let error as APIError {
				if stop(on: error) { return }
				policy.probeFailed()
				status = .offline
			} catch {
				policy.probeFailed()
				status = .offline
			}
		}
	}

	private func poll(_ api: GuildhallAPI) async throws {
		let reply = try await api.view("/api/sessions")
		guard reply.status == 200 else { throw APIError.server(status: reply.status, message: reply.errorText) }
		apply(try SessionsSnapshot.decode(reply.data), live: false)
	}

	/// Keeps a snapshot. Every message is the whole list, so it replaces, never merges.
	func apply(_ snapshot: SessionsSnapshot, live: Bool) {
		sessions = snapshot.sessions
		receivedAt = Date()
		serverVersion = snapshot.version
		lastError = nil
		if live { status = .live }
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
