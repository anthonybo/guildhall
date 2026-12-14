import Foundation
import Testing

@testable import Guildhall

/// Approving, denying, revoking and polling control requests, against a stub server
/// (API.md §9.3-9.6).
@MainActor
struct GrantsModelTests {
	static let list = "GET /api/grants"
	static let approve = "POST /api/grant/approve"
	static let deny = "POST /api/grant/deny"
	static let revoke = "POST /api/grant/revoke"

	static let pendingID = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
	static let activeID = "0f9e8d7c6b5a49382716f5e4d3c2b1a0"

	static func pending(minutes: Int = 60) -> String {
		#"{"id":"\#(pendingID)","from":"192.0.2.7","label":"mac-mini","code":"4821","minutes":\#(minutes),"ageMs":12000}"#
	}
	static func active(expires: Double = 1_797_267_465_609) -> String {
		#"{"id":"\#(activeID)","from":"192.0.2.7","label":"mac-mini","expires":\#(Int(expires))}"#
	}
	static func grants(pending: [String] = [], active: [String] = []) -> StubServer.Reply {
		.json(200, #"{"pending":[\#(pending.joined(separator: ","))],"active":[\#(active.joined(separator: ","))]}"#)
	}

	static func model(_ server: StubServer, sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }) -> GrantsModel {
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		return GrantsModel(api: GrantsAPI(api), sleep: sleep)
	}

	static func body(_ seen: StubServer.Seen) -> [String: AnyHashable] {
		(try? JSONSerialization.jsonObject(with: seen.body ?? Data())) as? [String: AnyHashable] ?? [:]
	}

	static func until(_ what: String, _ condition: () -> Bool) async throws {
		for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
		#expect(condition(), "timed out waiting for \(what)")
	}

	@Test func readsPendingAndActive() async throws {
		let server = StubServer()
		server.on(Self.list, Self.grants(pending: [Self.pending()], active: [Self.active()]))
		let model = Self.model(server)
		await model.refresh()
		#expect(model.status == .live)
		#expect(model.list.pending.map(\.code) == ["4821"])
		#expect(model.list.pending.first?.label == "mac-mini")
		#expect(model.list.active.map(\.id) == [Self.activeID])
		// A control read: the password goes with it.
		#expect(server.requests(Self.list).first?.header(APIClient.controlHeader) == "TEST-ONLY-control")
	}

	@Test func approveSendsTheRequestedMinutesByDefault() async throws {
		let server = StubServer()
		server.on(Self.list, Self.grants(pending: [Self.pending(minutes: 15)]), Self.grants(active: [Self.active()]))
		server.on(Self.approve, .json(200, #"{"ok":true,"expires":1797267465609}"#))
		let model = Self.model(server)
		await model.refresh()
		let request = try #require(model.list.pending.first)
		#expect(model.minutes(for: request) == 15)
		await model.approve(request)
		let sent = try #require(server.requests(Self.approve).first)
		#expect(Self.body(sent) == ["id": Self.pendingID, "minutes": 15])
		#expect(model.list.pending.isEmpty)
		#expect(model.list.active.map(\.id) == [Self.activeID])
	}

	@Test func approveSendsTheChosenMinutes() async throws {
		let server = StubServer()
		server.on(Self.list, Self.grants(pending: [Self.pending(minutes: 60)]), Self.grants())
		server.on(Self.approve, .json(200, #"{"ok":true,"expires":1797267465609}"#))
		let model = Self.model(server)
		await model.refresh()
		let request = try #require(model.list.pending.first)
		model.choose(480, for: request)
		model.choose(7, for: request)  // not a duration the server grants: ignored
		await model.approve(request)
		#expect(Self.body(try #require(server.requests(Self.approve).first)) == ["id": Self.pendingID, "minutes": 480])
	}

	@Test func denySendsTheID() async throws {
		let server = StubServer()
		server.on(Self.list, Self.grants(pending: [Self.pending()]), Self.grants())
		server.on(Self.deny, .json(200, #"{"ok":true}"#))
		let model = Self.model(server)
		await model.refresh()
		await model.deny(try #require(model.list.pending.first))
		#expect(server.requests(Self.deny).map(Self.body) == [["id": Self.pendingID]])
		#expect(server.requests(Self.approve).isEmpty)
		#expect(model.list.pending.isEmpty)
	}

	@Test func revokeSendsTheID() async throws {
		let server = StubServer()
		server.on(Self.list, Self.grants(active: [Self.active()]), Self.grants())
		server.on(Self.revoke, .json(200, #"{"ok":true}"#))
		let model = Self.model(server)
		await model.refresh()
		await model.revoke(try #require(model.list.active.first))
		#expect(server.requests(Self.revoke).map(Self.body) == [["id": Self.activeID]])
		#expect(model.list.active.isEmpty)
	}

	/// An answered or expired request: the server's words, and the list read again.
	@Test func aGoneRequestShowsTheServersWords() async throws {
		let server = StubServer()
		server.on(Self.list, Self.grants(pending: [Self.pending()]), Self.grants())
		server.on(Self.approve, .json(404, #"{"error":"no such request"}"#))
		let model = Self.model(server)
		await model.refresh()
		await model.approve(try #require(model.list.pending.first))
		#expect(model.actionError == "No such request: it expired, or was already answered.")
		#expect(!model.halted)
		#expect(model.list.pending.isEmpty)
		#expect(server.requests(Self.approve).count == 1, "never retried")
	}

	/// Too many grants is a 429 that comes AFTER the password was accepted. It must not
	/// latch as a lockout: that would stop every control screen over a full list.
	@Test func tooManyGrantsIsNotALockout() async throws {
		let server = StubServer()
		server.on(Self.list, Self.grants(pending: [Self.pending()]))
		server.on(Self.approve, .json(429, #"{"error":"too many grants at once, revoke one"}"#))
		let model = Self.model(server)
		await model.refresh()
		await model.approve(try #require(model.list.pending.first))
		#expect(model.actionError == "Too many grants at once, revoke one")
		#expect(!model.halted)
		#expect(await model.api.api.controlRefusal == nil)
		#expect(server.requests(Self.list).count == 2, "the list is read again, so the gate is still open")
	}

	@Test(arguments: [
		(StubServer.Reply.json(401, #"{"error":"wrong control password"}"#), ControlRefusal.wrongPassword),
		(StubServer.Reply.json(403, #"{"error":"control is off"}"#), ControlRefusal.off),
		(StubServer.Reply.json(429, #"{"error":"too many wrong tries, wait 30s"}"#), ControlRefusal.locked("too many wrong tries, wait 30s")),
	])
	func aRefusalLatchesAndStopsPolling(_ refusal: StubServer.Reply, _ latched: ControlRefusal) async throws {
		let server = StubServer()
		server.on(Self.list, refusal, Self.grants())
		let model = Self.model(server) { _ in try await Task.sleep(for: .milliseconds(1)) }
		model.setVisible(true)
		try await Self.until("stopped") { model.halted }
		#expect(model.status == .stopped(latched.message))
		#expect(!model.polling)
		#expect(await model.api.api.controlRefusal == latched)
		try await Task.sleep(for: .milliseconds(100))
		#expect(server.requests(Self.list).count == 1, "a refused password is never sent again on a timer")

		// Approving through the latch does not reach the server either.
		await model.approve(PendingGrant(id: Self.pendingID, from: "192.0.2.7", label: "", code: "4821", minutes: 60, ageMs: 0))
		#expect(server.requests(Self.approve).isEmpty)

		// Try again: one request, and polling resumes.
		model.resume()
		try await Self.until("live") { model.status == .live }
		#expect(server.requests(Self.list).count >= 2)
		model.setVisible(false)
	}

	/// The same latch as the terminal and history: a refusal they saw stops this too.
	@Test func aRefusalSeenElsewhereStopsThisWithoutSending() async throws {
		let server = StubServer()
		server.on("GET /api/screen", .json(401, #"{"error":"wrong control password"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		_ = try? await ControlAPI(api).screen(sessionID: SessionID("starting-1")!)
		let model = GrantsModel(api: GrantsAPI(api), sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
		await model.refresh()
		#expect(model.halted)
		#expect(server.requests(Self.list).isEmpty)
	}

	@Test func pollsOnlyWhileVisibleAndActive() async throws {
		let server = StubServer()
		server.on(Self.list, Self.grants())
		let model = Self.model(server) { _ in try await Task.sleep(for: .milliseconds(5)) }
		#expect(!model.polling)

		model.setVisible(true)
		try await Self.until("two reads") { server.requests(Self.list).count >= 2 }
		model.setVisible(false)
		#expect(!model.polling)
		let afterHidden = server.requests(Self.list).count
		try await Task.sleep(for: .milliseconds(100))
		#expect(server.requests(Self.list).count <= afterHidden + 1, "at most the read already in the air")
		let settled = server.requests(Self.list).count

		// Back on screen but the app is in the background: still nothing.
		model.setActive(false)
		model.setVisible(true)
		#expect(!model.polling)
		try await Task.sleep(for: .milliseconds(100))
		#expect(server.requests(Self.list).count == settled)

		model.setActive(true)
		#expect(model.polling)
		try await Self.until("polling again") { server.requests(Self.list).count > settled }
		model.setActive(false)
		#expect(!model.polling)
	}

	@Test func healthyPollingIsEveryFiveSeconds() async throws {
		let server = StubServer()
		server.on(Self.list, Self.grants())
		let waits = HistoryLifecycleTests.Waits()
		let model = Self.model(server) { d in
			waits.record(d)
			try await Task.sleep(for: .milliseconds(1))
		}
		model.setVisible(true)
		try await Self.until("three waits") { waits.all.count >= 3 }
		model.setVisible(false)
		#expect(Set(waits.all) == [.seconds(5)])
	}

	@Test func spans() {
		#expect(GrantsModel.span(12) == "12 s")
		#expect(GrantsModel.span(-3) == "0 s")
		#expect(GrantsModel.span(180) == "3 min")
		#expect(GrantsModel.span(3900) == "1 h 5 min")
		#expect(GrantsAPI.durations.map(GrantsModel.label) == ["15 min", "1 h", "8 h"])
	}
}
