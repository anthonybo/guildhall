import Foundation
import Testing

@testable import Guildhall

/// Decoding a server this app does not control: new fields, missing fields, and a
/// field of the wrong type must never empty the list.
struct SessionDecodingTests {
	/// Shaped like `node dist/main.mjs --sessions`, with every name and id made up.
	static let fixture = #"""
	{
	  "sessions": [
	    {
	      "id": "00000000-0000-4000-8000-000000000001", "pid": 12345,
	      "name": "example-project-80", "proj": "example-project",
	      "cwd": "/Users/you/projects/example-project",
	      "state": "parked", "stale": 230983983,
	      "title": "Plan the site redesign",
	      "doing": "The site preview is down again.", "short": "",
	      "last": "The site preview is down again.",
	      "ctxUsed": 104993, "ctxLimit": 200000,
	      "tab": 7, "workspace": "0E95D790-0000-4000-8000-000000000001", "unread": false,
	      "surface": "2A03F0DE-0000-4000-8000-000000000001",
	      "panes": [
	        { "surface": "2A03F0DE-0000-4000-8000-000000000001", "title": "Plan the site redesign" },
	        { "surface": "02C53F18-0000-4000-8000-000000000002", "title": "~/projects/example-project" }
	      ],
	      "toolKind": "run", "turns": 1190, "agents": "145 dispatched",
	      "level": 47, "xp": 35619, "palette": 3, "hueShift": 0,
	      "team": { "name": "example-team", "members": [] },
	      "somethingNew": { "nested": [1, 2, 3] }
	    },
	    {
	      "id": "starting-4242", "state": "needs",
	      "waitingFor": "a prompt before it can start", "short": "waiting to start", "stale": 0
	    },
	    { "id": "00000000-0000-4000-8000-000000000003", "state": "pondering", "tab": "seven", "stale": 1.5 },
	    { "name": "no id, so it is dropped" }
	  ],
	  "at": 1795724065252,
	  "version": "0.15.0 · c6ab0e1",
	  "update": null,
	  "client": "177224:1795722307444;",
	  "aNewTopLevelField": true
	}
	"""#

	@Test func decodesTheFixture() throws {
		let snapshot = try SessionsSnapshot.decode(Data(Self.fixture.utf8))
		#expect(snapshot.sessions.map(\.id) == [
			"00000000-0000-4000-8000-000000000001", "starting-4242", "00000000-0000-4000-8000-000000000003",
		])
		#expect(snapshot.version == "0.15.0 · c6ab0e1")
		#expect(snapshot.update == nil)

		let full = snapshot.sessions[0]
		#expect(full.state == .parked)
		// The project, not the internal "-80" name: the browser shows "example-project".
		#expect(full.displayName == "example-project")
		#expect(full.panes?.count == 2)
		#expect(full.hasTerminal)
		#expect(full.stale == 230983983)
		// `short` is "", so the longer line is what the row shows.
		#expect(full.activity == "The site preview is down again.")
	}

	@Test func waitingToStartRow() throws {
		let row = try SessionsSnapshot.decode(Data(Self.fixture.utf8)).sessions[1]
		#expect(row.state == .needs)
		#expect(row.unread == nil)
		#expect(!row.hasTerminal)
		#expect(row.activity == "waiting to start")
		#expect(row.displayName == "Session")
	}

	@Test func wrongTypesCostOnlyThatField() throws {
		let row = try SessionsSnapshot.decode(Data(Self.fixture.utf8)).sessions[2]
		#expect(row.tab == nil)
		#expect(row.stale == 1.5)
		#expect(row.state == .unknown("pondering"))
		#expect(SessionGroup(row.state) == .idle)
	}

	@Test func onlyIdIsRequired() throws {
		let snapshot = try SessionsSnapshot.decode(Data(#"{"sessions":[{"id":"starting-1"}]}"#.utf8))
		#expect(snapshot.sessions.first?.id == "starting-1")
		#expect(snapshot.sessions.first?.state == .unknown(""))
	}

	@Test func notASessionListIsAnError() {
		#expect(throws: APIError.self) { try SessionsSnapshot.decode(Data("<html></html>".utf8)) }
		#expect(throws: APIError.self) { try SessionsSnapshot.decode(Data(#"{"sessions":"no"}"#.utf8)) }
	}
}

struct SessionListLogicTests {
	private func session(_ id: String, _ state: String, stale: Double?, name: String = "example-project") -> Session {
		var s = Session(id: id)
		s.stateRaw = state
		s.stale = stale
		s.name = name
		return s
	}

	@Test func sectionsInOrderAndEmptyOnesLeftOut() {
		let sections = SessionSection.make([
			session("a", "parked", stale: 10),
			session("b", "working", stale: 10),
			session("c", "needs", stale: 10),
			session("d", "done", stale: 10),
		])
		#expect(sections.map(\.group) == [.needsYou, .working, .finished, .idle])
		#expect(SessionSection.make([session("a", "shell", stale: 1)]).map(\.group) == [.working])
	}

	@Test func needsYouHoldsErrorsAndQuestionsErrorsFirst() {
		let sections = SessionSection.make([
			session("q", "needs", stale: 5),
			session("e", "error", stale: 500),
			session("r", "review", stale: 1),
		])
		#expect(sections.first?.sessions.map(\.id) == ["e", "q"])
		#expect(sections.last?.sessions.map(\.id) == ["r"])
	}

	@Test func withinAStateMostRecentFirstThenStable() {
		let rows = SessionSection.make([
			session("old", "working", stale: 9000),
			session("unknown-age", "working", stale: nil),
			session("new", "working", stale: 10),
			session("z-tie", "working", stale: 50, name: "zeta"),
			session("a-tie", "working", stale: 50, name: "alpha"),
		]).first?.sessions.map(\.id)
		#expect(rows == ["new", "a-tie", "z-tie", "old", "unknown-age"])
	}

	@Test func ageAddsTimeSinceTheSnapshot() {
		let received = Date(timeIntervalSince1970: 1000)
		let age = Age.seconds(stale: 30_000, receivedAt: received, now: received.addingTimeInterval(45))
		#expect(age == 75)
		#expect(Age.short(75) == "1m")
		#expect(Age.short(59) == "now")
		#expect(Age.short(7200) == "2h")
		#expect(Age.spoken(60) == "1 minute ago")
		#expect(Age.spoken(7200) == "2 hours ago")
		#expect(Age.seconds(stale: nil, receivedAt: received, now: received) == nil)
	}

	@Test func everyStateHasALabelAndSymbol() {
		for raw in ["error", "needs", "working", "shell", "review", "done", "parked", "pondering"] {
			let style = StateStyle(SessionState(raw))
			#expect(!style.label.isEmpty && !style.symbol.isEmpty)
		}
	}
}

struct ReconnectPolicyTests {
	@Test func backsOffToThirtySecondsAndResets() {
		var policy = ReconnectPolicy()
		var waits: [Duration] = []
		for _ in 0..<7 {
			waits.append(policy.wait)
			policy.probeFailed()
		}
		#expect(waits == [1, 2, 4, 8, 16, 30, 30].map { .seconds($0) })
		policy.probeAnswered()
		#expect(policy.wait == .seconds(1))
	}

	@Test func pollsAfterThreeStreamsThatDeliveredNothing() {
		var policy = ReconnectPolicy()
		for _ in 0..<2 {
			policy.streamEnded(delivered: false)
			policy.probeAnswered()
		}
		#expect(!policy.polling)
		policy.streamEnded(delivered: false)
		policy.probeAnswered()
		#expect(policy.polling)
		#expect(policy.wait == ReconnectPolicy.pollInterval)
		#expect(!policy.shouldOpenStream(sinceLastAttempt: .seconds(10)))
		#expect(policy.shouldOpenStream(sinceLastAttempt: ReconnectPolicy.streamRetryInterval))
		policy.streamEnded(delivered: true)
		#expect(!policy.polling)
		#expect(policy.shouldOpenStream(sinceLastAttempt: .seconds(1)))
	}

	/// A server restart: the stream fails because nothing is there, and so does the
	/// probe. That says nothing about streams, so it must not end in polling.
	@Test func streamsFailingWhileTheServerIsDownDoNotCount() {
		var policy = ReconnectPolicy()
		for _ in 0..<5 {
			policy.streamEnded(delivered: false)
			policy.probeFailed()
		}
		policy.probeAnswered()
		#expect(!policy.polling)
		#expect(policy.streamFailures == 0)
	}

	/// With the probe that follows every ended stream, as the feed's loop runs it:
	/// without the probe this passed while every delivering stream was being counted
	/// as a failure the moment the next probe answered.
	@Test func aStreamThatDeliversNeverFallsBackToPolling() {
		var policy = ReconnectPolicy()
		for _ in 0..<10 {
			policy.streamEnded(delivered: true)
			policy.probeAnswered()
		}
		#expect(!policy.polling)
		#expect(policy.streamFailures == 0)
	}
}

@MainActor
struct SessionStoreTests {
	@Test func noPasscodeIsNotConfiguredAndSendsNothing() {
		let server = StubServer()
		let store = SessionStore { client in GuildhallAPI(client: client, store: MemorySidStore(), session: StubServer.session()) }
		store.configure(APIClient(base: server.base, passcode: "", controlPassword: ""))
		#expect(store.status == .notConfigured)
		#expect(store.control == nil)
		#expect(server.requests.isEmpty)
	}

	@Test func wrongPasscodeStopsTheFeedWithoutRetrying() async throws {
		let server = StubServer()
		server.on("POST /auth", .html(401))
		let store = SessionStore { client in GuildhallAPI(client: client, store: MemorySidStore(), session: StubServer.session()) }
		store.configure(APIClient(base: server.base, passcode: "1234", controlPassword: ""))
		for _ in 0..<50 where store.status == .connecting { try await Task.sleep(for: .milliseconds(20)) }
		#expect(store.status == .stopped(.wrongPasscode))
		// Long enough for the 1 s retry it must NOT make.
		try await Task.sleep(for: .milliseconds(1500))
		#expect(server.requests("POST /auth").count == 1)
	}

	@Test func bannerOffersSettingsOnlyForWhatSettingsFixes() {
		#expect(FeedBanner.Content(.stopped(.wrongPasscode), lastError: nil)?.offersSettings == true)
		#expect(FeedBanner.Content(.offline, lastError: "x")?.offersSettings == false)
		#expect(FeedBanner.Content(.live, lastError: nil) == nil)
	}
}
