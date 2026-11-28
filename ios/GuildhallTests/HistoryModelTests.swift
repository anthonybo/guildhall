import Foundation
import Testing

@testable import Guildhall

/// Paging, staying current and stopping, against a stub server — the rules of
/// `web/transcript.ts` as `HistoryModel` keeps them.
@MainActor
struct HistoryModelTests {
	static let id = SessionID("starting-42")!
	static let route = "GET /api/transcript"

	static func text(_ s: String, _ role: String = "assistant") -> String {
		#"{"at":"","role":"\#(role)","kind":"text","text":"\#(s)"}"#
	}
	static func page(_ entries: [String], cursor: Int?, end: Int? = nil) -> StubServer.Reply {
		let c = cursor.map(String.init) ?? "null"
		let e = end.map { #","end":\#($0)"# } ?? ""
		return .json(200, #"{"entries":[\#(entries.joined(separator: ","))],"cursor":\#(c),"size":1000\#(e)}"#)
	}

	func model(_ server: StubServer) -> HistoryModel {
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		return HistoryModel(sessionID: Self.id, api: TranscriptAPI(api), sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
	}

	static func texts(_ model: HistoryModel) -> [String] {
		model.rows.compactMap {
			if case .reply(let t) = $0.content { return t }
			return nil
		}
	}

	@Test func readsNewestThenOlderPagesUntilTheStart() async throws {
		let server = StubServer()
		server.on(Self.route,
			Self.page([Self.text("three"), Self.text("four")], cursor: 200, end: 900),
			Self.page([Self.text("two")], cursor: 80),
			Self.page([Self.text("one")], cursor: nil))
		let model = model(server)

		await model.loadNewest()
		#expect(Self.texts(model) == ["three", "four"])
		#expect(model.end == 900)
		#expect(!model.exhausted)

		await model.loadOlder()
		await model.loadOlder()
		#expect(Self.texts(model) == ["one", "two", "three", "four"])
		#expect(model.exhausted)
		// Past the start nothing more is asked for.
		await model.loadOlder()

		let queries = server.requests(Self.route).map { $0.query ?? "" }
		#expect(queries.count == 3)
		#expect(queries[0] == "id=starting-42")
		#expect(queries[1] == "id=starting-42&before=200")
		#expect(queries[2] == "id=starting-42&before=80")
		// The control password goes with every one: these routes are control-gated.
		#expect(server.requests(Self.route).allSatisfy { $0.header(APIClient.controlHeader) == "TEST-ONLY-control" })
	}

	@Test func olderPagesKeepTheirRowIds() async throws {
		let server = StubServer()
		server.on(Self.route,
			Self.page([Self.text("new")], cursor: 50, end: 900),
			Self.page([Self.text("old")], cursor: nil))
		let model = model(server)
		await model.loadNewest()
		let newest = model.rows.map(\.id)
		await model.loadOlder()
		#expect(Array(model.rows.map(\.id).suffix(newest.count)) == newest)
		#expect(model.rows.first?.id == "b50-0")
	}

	/// `after=<end>` adds what was written since, and moves `end` on. A result that
	/// arrives after its call was drawn lands under it, because the page is rebuilt.
	@Test func catchUpAppendsAndPairsALateResult() async throws {
		let server = StubServer()
		server.on(Self.route,
			Self.page([#"{"role":"assistant","kind":"tool","text":"ls","tool":"Bash","id":"t1"}"#], cursor: nil, end: 900),
			.json(200, #"{"entries":[{"role":"user","kind":"result","text":"a.txt","for":"t1"},\#(Self.text("listed"))],"end":1200}"#),
			.json(200, #"{"entries":[],"end":1200}"#))
		let model = model(server)
		await model.loadNewest()
		guard case .run(let before) = model.rows.first?.content else { Issue.record("no run"); return }
		#expect(before.first?.result == nil)

		await model.catchUp()
		#expect(model.end == 1200)
		guard case .run(let after) = model.rows.first?.content else { Issue.record("no run"); return }
		#expect(after.first?.result?.text == "a.txt")
		#expect(Self.texts(model) == ["listed"])
		#expect(model.appended == 1)

		await model.catchUp()
		#expect(model.appended == 1)
		let queries = server.requests(Self.route).map { $0.query ?? "" }
		#expect(queries.suffix(2) == ["id=starting-42&after=900", "id=starting-42&after=1200"])
	}

	@Test func resetReloadsTheNewestPage() async throws {
		let server = StubServer()
		server.on(Self.route,
			Self.page([Self.text("old newest")], cursor: 10, end: 900),
			Self.page([Self.text("older")], cursor: nil),
			.json(200, #"{"reset":true}"#),
			Self.page([Self.text("fresh")], cursor: 5000, end: 9000))
		let model = model(server)
		await model.loadNewest()
		await model.loadOlder()
		#expect(model.exhausted)

		await model.catchUp()
		#expect(Self.texts(model) == ["fresh"])
		#expect(model.end == 9000)
		#expect(model.cursor == 5000)
		#expect(!model.exhausted)
		#expect(server.requests(Self.route).last?.query == "id=starting-42")
	}

	/// A refused password stops everything: no further request goes out, from the poll
	/// or from scrolling, because each one would burn a try.
	@Test func refusalStopsAndNeverRetries() async throws {
		let server = StubServer()
		server.on(Self.route,
			Self.page([Self.text("hi")], cursor: 10, end: 900),
			.json(401, #"{"error":"wrong control password"}"#))
		let model = model(server)
		await model.loadNewest()
		await model.catchUp()
		#expect(model.halted)
		#expect(Self.texts(model) == ["hi"])

		await model.catchUp()
		await model.loadOlder()
		await model.loadNewest()
		await model.loadOlder()
		// `resume()` is the person's own retry and costs one request; see
		// HistoryLifecycleTests.
		#expect(server.requests(Self.route).count == 2)
	}

	@Test func goneSessionStopsButTransientTroubleDoesNot() async throws {
		let server = StubServer()
		server.on(Self.route, .failure(.timedOut), .json(404, #"{"error":"no such session"}"#))
		let model = model(server)
		await model.loadNewest()
		#expect(model.status == .trouble(APIError.timedOut.message))
		await model.loadNewest()
		#expect(model.status == .stopped("no such session"))
	}

	@Test func historyImageGoesThroughTheControlGateAndIsCached() async throws {
		let server = StubServer()
		// A 1x1 PNG.
		let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!
		server.on("GET /api/history-image", StubServer.Reply(status: 200, headers: ["Content-Type": "image/png"], chunks: [png]))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let images = HistoryImages(api: TranscriptAPI(api), sessionID: Self.id)
		_ = try await images.image("100:0")
		_ = try await images.image("100:0")
		let seen = server.requests("GET /api/history-image")
		#expect(seen.count == 1)
		#expect(seen.first?.query == "id=starting-42&ref=100:0")
		#expect(seen.first?.header(APIClient.controlHeader) == "TEST-ONLY-control")
		#expect(await images.count == 1)
	}
}
