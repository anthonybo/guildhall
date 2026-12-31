import Foundation
import Testing
import UIKit

@testable import Guildhall

/// The desktop film (B-51) against a stub server, and its pure rules.
struct DesktopFilmTests {
	/// A packet as src/desktop/film.ts writes it.
	private static func packet(_ kind: UInt8, _ at: Double, _ body: Data = Data()) -> Data {
		var d = Data()
		withUnsafeBytes(of: UInt32(body.count).bigEndian) { d.append(contentsOf: $0) }
		withUnsafeBytes(of: at.bitPattern.bigEndian) { d.append(contentsOf: $0) }
		d.append(kind)
		return d + body
	}

	private static func jpeg(_ side: CGFloat) -> Data {
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).jpegData(withCompressionQuality: 0.5) { c in
			UIColor.red.setFill()
			c.fill(CGRect(x: 0, y: 0, width: side, height: side))
		}
	}

	private static let screens = StubServer.Reply.json(200, #"{"screens":[{"i":0,"w":1920,"h":1080,"primary":true}]}"#)

	@MainActor private func until(_ done: @MainActor () -> Bool) async -> Bool {
		for _ in 0 ..< 300 {
			if done() { return true }
			try? await Task.sleep(for: .milliseconds(20))
		}
		return done()
	}

	@Test func packetsArePutTogetherFromChunksThatEndAnywhere() {
		let all = Self.packet(1, 1_767_000_000_123, Data("one".utf8)) + Self.packet(2, 2) + Self.packet(1, 3, Data(repeating: 7, count: 5_000))
		for size in [1, 13, 700, all.count] {
			var u = FilmUnpacker()
			var got: [FilmPacket] = []
			for i in stride(from: 0, to: all.count, by: size) { got += u.push(all[i ..< min(i + size, all.count)]) }
			#expect(got.map(\.kind) == [1, 2, 1])
			#expect(got.map(\.at) == [1_767_000_000_123, 2, 3])
			#expect(got.first?.body == Data("one".utf8) && got.last?.body.count == 5_000)
		}
	}

	@Test func bunchedPicturesAreDueAtThePaceTheyWereTaken() {
		var c = FilmClock()
		for i in 0 ..< 60 {
			let at = Double(i * 40)
			c.came(at + 5_000, now: (at / 120).rounded(.up) * 120 + 10)
		}
		#expect(c.due(1_040) - c.due(1_000) == 40)
		#expect(c.slack > 100, "waits as long as the bunches need")
		#expect(!c.overloaded)
		for i in 60 ..< 75 { c.came(Double(i * 40) + 5_000, now: Double(i * 40) + 900) }
		#expect(c.overloaded)
	}

	@Test func aPoorLineGetsLessAndZoomedInGetsFewerNotBlurrier() {
		var l = FilmLevel()
		#expect(l.ask(width: 2_622, zoomed: false) == (2_720, 24))
		l.lower(at: 0)
		#expect(l.ask(width: 2_622, zoomed: false) == (1_920, 20))
		#expect(l.ask(width: 2_622, zoomed: true) == (2_720, 15))
		l.look(at: 80_000)
		#expect(l.ask(width: 660, zoomed: false).fps == 20, "not tried again too soon")
		l.look(at: 91_000)
		#expect(l.ask(width: 660, zoomed: false) == (800, 24))
		l.costly = true
		#expect(l.ask(width: 2_622, zoomed: false) == (960, 10), "where data costs money")
	}

	@MainActor @Test func theFilmPlaysAndIsAskedForBehindTheControlPassword() async throws {
		let server = StubServer()
		server.on("GET /api/desktop/screens", Self.screens)
		let film = Self.packet(1, 1, Self.jpeg(40)) + Self.packet(1, 41, Self.jpeg(80))
		server.on("GET /api/desktop/stream", StubServer.Reply(status: 200, headers: ["Content-Type": "application/octet-stream"], chunks: [film.prefix(30), film.dropFirst(30)]), .hang)
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let model = DesktopModel()
		model.show(api)
		#expect(await until { server.requests("GET /api/desktop/stream").count == 2 }, "asked again when the answer ends")
		#expect(await until { model.image?.size.width == 80 }, "the last picture is shown although its answer has ended")
		model.close()
		let seen = try #require(server.requests("GET /api/desktop/stream").first)
		#expect(seen.header(APIClient.controlHeader) == "TEST-ONLY-control")
		#expect(seen.query?.contains("fps=") == true)
		#expect(server.requests("GET /api/desktop/frame").isEmpty)
	}

	@MainActor @Test func aLockedScreenIsSaidAndAPictureClearsIt() async {
		let server = StubServer()
		server.on("GET /api/desktop/screens", Self.screens)
		let ok = ["Content-Type": "application/octet-stream"]
		server.on("GET /api/desktop/stream", StubServer.Reply(status: 200, headers: ok, chunks: [Self.packet(3, 1, Data("locked".utf8))]), .hang)
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let model = DesktopModel()
		model.show(api)
		#expect(await until { model.note == "The screen is locked, or an admin prompt is up." })
		model.close()
	}

	@MainActor @Test func anOlderComputerIsAskedOneByOne() async {
		let server = StubServer()
		server.on("GET /api/desktop/screens", Self.screens)
		server.on("GET /api/desktop/stream", .json(404, "not found"))
		server.on("GET /api/desktop/frame", StubServer.Reply(status: 200, headers: ["Content-Type": "image/jpeg", "ETag": "\"d1\""], chunks: [Self.jpeg(40)]))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let model = DesktopModel()
		model.show(api)
		#expect(await until { model.image != nil })
		model.close()
		#expect(server.requests("GET /api/desktop/stream").count == 1, "asked once, not on every picture")
	}

	/// The PC was updated while the app was open, and the app went on asking one by one until
	/// it was restarted: "still laggy" (2026-12-28).
	@MainActor @Test func aComputerUpdatedMeanwhileIsAskedForTheFilmAgain() async {
		for reopened in [false, true] {
			let server = StubServer()
			server.on("GET /api/desktop/screens", Self.screens)
			server.on("GET /api/desktop/stream", .json(404, "not found"), .hang)
			server.on("GET /api/desktop/frame", StubServer.Reply(status: 200, headers: ["Content-Type": "image/jpeg", "ETag": "\"d1\""], chunks: [Self.jpeg(40)]))
			let (api, _) = server.api(sid: "TEST-ONLY-sid")
			let model = DesktopModel()
			model.filmAgain = reopened ? 3_600 : 0.5
			model.show(api)
			#expect(await until { model.image != nil })
			if reopened {
				model.close()
				model.show(api)
			}
			#expect(await until { server.requests("GET /api/desktop/stream").count == 2 }, "reopened: \(reopened)")
			model.close()
		}
	}

	@MainActor @Test func aRefusedPasswordStopsAfterOneTry() async {
		let server = StubServer()
		server.on("GET /api/desktop/screens", .json(401, #"{"error":"wrong control password"}"#))
		server.on("GET /api/desktop/stream", .json(401, #"{"error":"wrong control password"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let model = DesktopModel()
		model.show(api)
		#expect(await until { model.halted })
		model.close()
		#expect(server.requests.filter { $0.path.hasPrefix("/api/desktop") }.count == 1)
	}
}
