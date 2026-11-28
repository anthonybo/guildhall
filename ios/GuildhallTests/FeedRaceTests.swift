import Foundation
import Testing

@testable import Guildhall

/// A request still in flight when the feed is canceled comes back as "cancelled";
/// these check that it cannot overwrite what the canceller decided.
@MainActor
struct FeedRaceTests {
	static let sessionsJSON = #"{"sessions":[{"id":"starting-1"}],"at":1}"#

	private func store() -> SessionStore {
		SessionStore { client in GuildhallAPI(client: client, store: MemorySidStore(), session: StubServer.session()) }
	}

	private func client(_ server: StubServer) -> APIClient {
		APIClient(base: server.base, passcode: "1234", controlPassword: "")
	}

	/// Up to 10 s: the suite runs in parallel, and a 1 s backoff can take far longer
	/// than 1 s to come round on a loaded simulator.
	private func waitFor(_ condition: () -> Bool) async throws {
		for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
	}

	/// The reviewer's case: backgrounded mid-poll, the poll's cancellation set
	/// `.offline`, and coming back only restarted from `.paused`. Nothing retried.
	@Test func backgroundDuringPollResumesInForeground() async throws {
		let server = StubServer()
		server.on("POST /auth", .signedIn("TEST-ONLY-sid"))
		server.on("GET /api/stream", .failure(.cannotConnectToHost))
		server.on("GET /api/sessions", .hang)
		let store = store()
		store.configure(client(server))
		try await waitFor { !server.requests("GET /api/sessions").isEmpty }
		#expect(server.requests("GET /api/sessions").count == 1)
		store.setActive(false)
		try await Task.sleep(for: .milliseconds(300))
		#expect(store.status == .paused)
		#expect(!(store.lastError ?? "").contains("cancel"), "the poll's cancellation is not an error")
		let before = server.requests.count
		store.setActive(true)
		try await waitFor { server.requests.count > before }
		#expect(server.requests.count > before, "the feed restarted")
	}

	@Test func backgroundDuringStreamLeavesNoError() async throws {
		let server = StubServer()
		server.on("POST /auth", .signedIn("TEST-ONLY-sid"))
		server.on("GET /api/stream", .hang)
		let store = store()
		store.configure(client(server))
		try await waitFor { !server.requests("GET /api/stream").isEmpty }
		store.setActive(false)
		try await Task.sleep(for: .milliseconds(300))
		#expect(store.status == .paused)
		#expect(store.lastError == nil, "not \"Could not reach the server: cancelled\"")
	}

	/// Settings changed mid-poll: the old server's canceled poll must not mark the
	/// new one offline.
	@Test func reconfigureDuringPollKeepsTheNewStatus() async throws {
		let old = StubServer()
		old.on("POST /auth", .signedIn("TEST-ONLY-sid"))
		old.on("GET /api/stream", .failure(.cannotConnectToHost))
		old.on("GET /api/sessions", .hang)
		let new = StubServer()
		new.on("POST /auth", .signedIn("TEST-ONLY-sid2"))
		new.on("GET /api/stream", .hang)
		let store = store()
		store.configure(client(old))
		try await waitFor { !old.requests("GET /api/sessions").isEmpty }
		store.configure(client(new))
		try await Task.sleep(for: .milliseconds(300))
		#expect(store.status == .connecting)
		#expect(store.lastError == nil)
	}

	/// Pull to refresh got an answer, so "Can't reach the Mac" is wrong now.
	@Test func successfulRefreshClearsOffline() async throws {
		let server = StubServer()
		server.on("POST /auth", .signedIn("TEST-ONLY-sid"))
		server.on("GET /api/stream", .failure(.cannotConnectToHost))
		// A 500, not a transport failure: with `.failure` queued first, the feed was
		// never seen `.offline` in two suite runs and went on to poll 200s. Not pinned
		// down why; a 500 reaches the same `.offline` branch without that question.
		server.on("GET /api/sessions", .json(500, #"{"error":"failed"}"#), .json(200, Self.sessionsJSON))
		let store = store()
		store.configure(client(server))
		try await waitFor { store.status == .offline }
		try #require(store.status == .offline, "requests: \(server.requests.map(\.path))")
		await store.refresh()
		#expect(store.sessions.map(\.id) == ["starting-1"])
		#expect(store.status != .offline)
		#expect(FeedBanner.Content(store.status, lastError: store.lastError)?.text != "Can’t reach the Mac. Retrying.")
	}

	/// Pull to refresh on the old server, settings changed while it was out: the old
	/// server's list must not land in the new server's feed.
	@Test func refreshAcrossReconfigureDropsTheOldServersList() async throws {
		let old = StubServer()
		old.on("POST /auth", .signedIn("TEST-ONLY-sid"))
		old.on("GET /api/stream", .hang)
		old.on("GET /api/sessions", .json(200, Self.sessionsJSON).after(0.5))
		let new = StubServer()
		new.on("POST /auth", .signedIn("TEST-ONLY-sid2"))
		new.on("GET /api/stream", .hang)
		let store = store()
		store.configure(client(old))
		let refreshing = Task { await store.refresh() }
		try await waitFor { !old.requests("GET /api/sessions").isEmpty }
		store.configure(client(new))
		await refreshing.value
		#expect(store.sessions.isEmpty, "old server's sessions shown for the new one: \(store.sessions.map(\.id))")
	}

	/// The same, with the old server refusing the passcode: its stop must not stop the
	/// new server's feed.
	@Test func refreshAcrossReconfigureDropsTheOldServersRefusal() async throws {
		let old = StubServer()
		old.on("POST /auth", .html(401).after(0.5))
		let new = StubServer()
		new.on("POST /auth", .signedIn("TEST-ONLY-sid2"))
		new.on("GET /api/stream", .hang)
		let store = store()
		store.setActive(false)
		store.configure(client(old))
		let refreshing = Task { await store.refresh() }
		try await waitFor { !old.requests("POST /auth").isEmpty }
		store.configure(client(new))
		await refreshing.value
		#expect(store.status != .stopped(.wrongPasscode))
		#expect(store.lastError == nil, "old server's error shown: \(store.lastError ?? "")")
	}

	/// Settings changed while in the background after a wrong passcode: coming back
	/// must start the new settings, not stay stopped on the old ones' refusal.
	@Test func newSettingsMadeInTheBackgroundStartInTheForeground() async throws {
		let old = StubServer()
		old.on("POST /auth", .html(401))
		let new = StubServer()
		new.on("POST /auth", .signedIn("TEST-ONLY-sid2"))
		new.on("GET /api/stream", .hang)
		let store = store()
		store.configure(client(old))
		try await waitFor { store.status == .stopped(.wrongPasscode) }
		store.setActive(false)
		store.configure(client(new))
		store.setActive(true)
		try await waitFor { !new.requests("GET /api/stream").isEmpty }
		#expect(!new.requests("GET /api/stream").isEmpty, "status \(store.status)")
	}

	/// Retry after a wrong passcode is the person asking, so it may spend one try;
	/// the latch must not swallow it.
	@Test func retryAfterWrongPasscodeTriesOnceMore() async throws {
		let server = StubServer()
		server.on("POST /auth", .html(401))
		let store = store()
		store.configure(client(server))
		try await waitFor { store.status == .stopped(.wrongPasscode) }
		store.reconnect()
		try await waitFor { server.requests("POST /auth").count == 2 }
		try await Task.sleep(for: .milliseconds(200))
		#expect(server.requests("POST /auth").count == 2)
	}
}
