import Foundation
import Testing
import UIKit

@testable import Guildhall

/// The history's retry, backoff, reading older pages while a catch-up is in flight,
/// and the picture cache's memory bound, against a stub server.
@MainActor
struct HistoryLifecycleTests {
	static let route = HistoryModelTests.route

	/// Every wait the loop asks for, returned at once.
	final class Waits: @unchecked Sendable {
		private let lock = NSLock()
		private var list: [Duration] = []
		var all: [Duration] { lock.withLock { list } }
		func record(_ d: Duration) { lock.withLock { list.append(d) } }
	}

	static func model(_ server: StubServer, sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }) -> HistoryModel {
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		return HistoryModel(sessionID: HistoryModelTests.id, api: TranscriptAPI(api), sleep: sleep)
	}

	@Test func tryAgainReachesTheServerOnceAfterControlOff() async throws {
		let server = StubServer()
		server.on(Self.route,
			.json(403, #"{"error":"control is off"}"#),
			HistoryModelTests.page([HistoryModelTests.text("hi")], cursor: nil, end: 10))
		let model = Self.model(server)
		await model.loadNewest()
		#expect(model.halted)
		model.start()
		await model.loadNewest()
		#expect(server.requests(Self.route).count == 1)

		model.resume()
		for _ in 0..<200 where model.status != .live { try await Task.sleep(for: .milliseconds(10)) }
		#expect(model.status == .live)
		#expect(HistoryModelTests.texts(model) == ["hi"])
		#expect(server.requests(Self.route).count == 2, "one tap, one request")
		model.stop()
	}

	/// An unreachable Mac is asked at 2, 4, 8, 16, then every 30 s — not every 3 s for
	/// as long as the history stays open.
	@Test func failuresBackOff() async throws {
		let server = StubServer()
		server.on(Self.route, .failure(.timedOut))
		let waits = Waits()
		let model = Self.model(server) { d in
			waits.record(d)
			try await Task.sleep(for: .milliseconds(1))
		}
		model.start()
		for _ in 0..<300 where waits.all.count < 6 { try await Task.sleep(for: .milliseconds(10)) }
		model.stop()
		#expect(Array(waits.all.prefix(6)) == [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30)])
	}

	@Test func healthyPollingStaysAtThreeSeconds() async throws {
		let server = StubServer()
		server.on(Self.route,
			HistoryModelTests.page([HistoryModelTests.text("hi")], cursor: nil, end: 10),
			.json(200, #"{"entries":[],"end":10}"#))
		let waits = Waits()
		let model = Self.model(server) { d in
			waits.record(d)
			try await Task.sleep(for: .milliseconds(1))
		}
		model.start()
		for _ in 0..<300 where waits.all.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
		model.stop()
		#expect(Set(waits.all) == [HistoryModel.interval])
	}

	/// The top spinner asks for an older page while a catch-up is in the air. The ask
	/// used to be dropped, leaving the spinner up with nothing coming.
	@Test func olderPageWaitsForACatchUpInsteadOfBeingDropped() async throws {
		let server = StubServer()
		server.on(Self.route,
			HistoryModelTests.page([HistoryModelTests.text("two")], cursor: 80, end: 900),
			.json(200, #"{"entries":[],"end":900}"#),
			HistoryModelTests.page([HistoryModelTests.text("one")], cursor: nil))
		let model = Self.model(server)
		await model.loadNewest()
		let catching = Task { await model.catchUp() }
		await Task.yield()
		await model.loadOlder()
		await catching.value
		#expect(HistoryModelTests.texts(model) == ["one", "two"])
		#expect(model.exhausted)
		#expect(!model.loadingOlder)
	}

	/// The spinner that asked for an older page scrolled away while a catch-up was in
	/// the air: once the catch-up lands, the page is not fetched for nobody.
	@Test func aCanceledOlderPageIsNotFetchedAfterTheWait() async throws {
		let server = StubServer()
		let hold = StubServer.Hold()
		server.on(Self.route,
			HistoryModelTests.page([HistoryModelTests.text("two")], cursor: 80, end: 900),
			StubServer.Reply.json(200, #"{"entries":[],"end":900}"#).held(hold),
			HistoryModelTests.page([HistoryModelTests.text("one")], cursor: nil))
		let model = Self.model(server)
		await model.loadNewest()
		let catching = Task { await model.catchUp() }
		for _ in 0..<300 where server.requests(Self.route).count < 2 { try await Task.sleep(for: .milliseconds(10)) }
		let older = Task { await model.loadOlder() }
		try await Task.sleep(for: .milliseconds(50))
		older.cancel()
		hold.release()
		await catching.value
		await older.value
		#expect(server.requests(Self.route).count == 2, "fetched an older page for a canceled ask")
		#expect(!model.loadingOlder)
	}

	/// Bounded by decoded bytes: with room for two, a third evicts the least recent.
	@Test func picturesAreBoundedByWhatTheyCost() async throws {
		let server = StubServer()
		let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!
		server.on("GET /api/history-image", StubServer.Reply(status: 200, headers: ["Content-Type": "image/png"], chunks: [png]))
		let each = HistoryImages.cost(try #require(UIImage(data: png)))
		#expect(each > 0)
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let images = HistoryImages(api: TranscriptAPI(api), sessionID: HistoryModelTests.id, budget: each * 2)
		_ = try await images.image("1:0")
		_ = try await images.image("2:0")
		_ = try await images.image("3:0")
		#expect(await images.count == 2)
		#expect(await images.bytes <= each * 2)
		// The first was evicted, so it is fetched again.
		_ = try await images.image("1:0")
		#expect(server.requests("GET /api/history-image").count == 4)
	}

	/// A 1600 px picture decoded is ~10 MB: the real budget keeps a handful, not 24.
	@Test func theBudgetHoldsAFewFullSizePictures() {
		let full = 1600 * 1200 * 4
		#expect(HistoryImages.budget / full >= 4)
		#expect(HistoryImages.budget / full < HistoryImages.limit)
	}
}
