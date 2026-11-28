import Foundation
import Testing

@testable import Guildhall

/// The 75 s give-up across a trip to the background, and the sheet's Try again, with
/// the clock injected.
@MainActor
struct SpawnClockTests {
	static let t0 = SpawnWaitTests.t0
	static func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
	static let started = SpawnAPI.Started(workspace: "WS", dir: "/p/a")

	/// Ten minutes in another app do not count toward the 75 s.
	@Test func timeInTheBackgroundDoesNotCount() {
		var wait = SpawnWait(started: Self.started, since: Self.t0)
		wait.pause(at: Self.at(10))
		#expect(wait.check([], now: Self.at(300), receivedAt: Self.at(5)) == .waiting, "paused")
		wait.resume(at: Self.at(610))
		// 20 s of looking, with a list received since coming back.
		#expect(wait.check([], now: Self.at(620), receivedAt: Self.at(615)) == .waiting)
		// 76 s of looking.
		#expect(wait.check([], now: Self.at(676), receivedAt: Self.at(675)) == .gaveUp)
	}

	/// Back from the background, the list is the one from before the app left. It
	/// cannot show the session that came up meanwhile, so it is not judged.
	@Test func aListFromBeforeTheTripIsNotJudged() {
		var wait = SpawnWait(started: Self.started, since: Self.t0)
		wait.pause(at: Self.at(70))
		wait.resume(at: Self.at(600))
		#expect(wait.check([], now: Self.at(700), receivedAt: Self.at(60)) == .waiting)
		#expect(wait.check([], now: Self.at(700), receivedAt: nil) == .waiting)
		#expect(wait.check([], now: Self.at(700), receivedAt: Self.at(601)) == .gaveUp)
	}

	@Test func aTripThatNeverHappenedChangesNothing() {
		var wait = SpawnWait(started: Self.started, since: Self.t0)
		wait.resume(at: Self.at(30))
		#expect(wait.check([], now: Self.at(75.5)) == .gaveUp)
	}

	@Test func theSheetsModelPausesItsClock() async {
		let server = StubServer()
		server.on("POST /api/spawn", .json(200, #"{"ok":true,"workspace":"WS-9","dir":"/p/a"}"#))
		let clock = NewSessionModelTests.Clock()
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let model = NewSessionModel(spawner: SpawnAPI(api), now: { clock.now })
		await model.start(.new(dir: "/p/a"), label: "Starting in a")
		clock.now = Self.at(10)
		model.pauseClock()
		clock.now = Self.at(610)
		model.resumeClock()
		clock.now = Self.at(612)
		#expect(model.observe([], receivedAt: Self.at(611)) == nil)
		#expect(model.waiting != nil)
		#expect(model.gaveUp == nil)
	}

	/// Backgrounded while the start's POST was in the air, and the reply landed while
	/// away: nothing was waiting to pause when the app left, so the clock must be paused
	/// when the wait begins, or the time away counts and the first look back gives up
	/// on the list from before the trip.
	@Test func aStartReplyLandingInTheBackgroundDoesNotRunTheClock() async throws {
		let server = StubServer()
		let hold = StubServer.Hold()
		server.on("POST /api/spawn", StubServer.Reply.json(200, #"{"ok":true,"workspace":"WS-9","dir":"/p/a"}"#).held(hold))
		let clock = NewSessionModelTests.Clock()
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let model = NewSessionModel(spawner: SpawnAPI(api), now: { clock.now })
		let starting = Task { await model.start(.new(dir: "/p/a"), label: "Starting in a") }
		for _ in 0..<300 where server.requests("POST /api/spawn").isEmpty { try await Task.sleep(for: .milliseconds(10)) }
		clock.now = Self.at(1)
		model.pauseClock()
		hold.release()
		await starting.value
		#expect(model.waiting?.pausedAt != nil, "the wait began unpaused in the background")
		clock.now = Self.at(600)
		model.resumeClock()
		#expect(model.observe([], receivedAt: Self.t0) == nil)
		#expect(model.gaveUp == nil, "gave up on a list from before the trip")
	}

	/// The lists were refused (control off). Try again clears the latch and reaches the
	/// server once; a plain reload, as after a 409, does not.
	@Test func tryAgainReachesTheServerOnce() async {
		let server = StubServer()
		server.on("GET /api/projects", .json(403, #"{"error":"control is off"}"#), .json(200, NewSessionModelTests.projectsJSON))
		server.on("GET /api/closed", .json(200, NewSessionModelTests.closedJSON))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let model = NewSessionModel(spawner: SpawnAPI(api))
		await model.load()
		guard case .failed = model.phase else { Issue.record("expected failed, got \(model.phase)"); return }
		await model.load()
		#expect(server.requests("GET /api/projects").count == 1, "latched: a reload sends nothing")
		await model.retry()
		#expect(model.phase == .ready)
		#expect(server.requests("GET /api/projects").count == 2)
	}
}
