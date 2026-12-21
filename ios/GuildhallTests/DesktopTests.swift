import Foundation
import Testing

@testable import Guildhall

/// The desktop view and process list (API.md "Desktop"), against a stub server, and the
/// pure rules their screens are built on. Nothing here reaches a real guildhall.
struct DesktopTests {
	@Test func framesCarryTheTagAndAStillScreenIsUnchanged() async throws {
		let server = StubServer()
		server.on("GET /api/desktop/frame",
		          StubServer.Reply(status: 200, headers: ["Content-Type": "image/jpeg", "ETag": "\"d1-1\""], chunks: [Data([0xFF, 0xD8, 0xFF])]),
		          StubServer.Reply(status: 304, headers: ["ETag": "\"d1-1\""]))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let desktop = DesktopAPI(api)
		#expect(try await desktop.frame(screen: 2, width: 640, etag: nil) == .changed(Data([0xFF, 0xD8, 0xFF]), etag: "\"d1-1\""))
		#expect(try await desktop.frame(screen: 2, width: 640, etag: "\"d1-1\"") == .unchanged)
		let seen = server.requests("GET /api/desktop/frame")
		#expect(seen.count == 2)
		#expect(seen[1].header("If-None-Match") == "\"d1-1\"")
		#expect(seen[0].header(APIClient.controlHeader) == "TEST-ONLY-control", "behind the control password, as a terminal is")
	}

	@Test func aLockedScreenSaysSoInWords() async throws {
		let server = StubServer()
		server.on("GET /api/desktop/frame", .json(503, #"{"error":"locked"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		do {
			_ = try await DesktopAPI(api).frame(screen: 0, width: 640, etag: nil)
			Issue.record("a 503 must throw")
		} catch {
			#expect(DesktopAPI.reason(error) == "The screen is locked, or an admin prompt is up.")
			#expect(!DesktopAPI.needsPerson(error), "a lock clears by itself: keep asking")
		}
	}

	@Test func aRefusedPasswordStopsAndNeedsAPerson() async throws {
		let server = StubServer()
		server.on("GET /api/desktop/procs", .json(401, #"{"error":"wrong control password"}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		do {
			_ = try await DesktopAPI(api).processes()
			Issue.record("a 401 must throw")
		} catch {
			#expect(DesktopAPI.needsPerson(error))
		}
	}

	@Test func processesDecodeAndEndSendsPidAndName() async throws {
		let server = StubServer()
		server.on("GET /api/desktop/procs", .json(200, #"""
			{"procs":[{"pid":10,"name":"PathOfExile","title":"Path of Exile 2","mb":5120,"cpu":31.5,"locked":null},
			{"pid":11,"name":"csrss","title":null,"mb":6,"cpu":null,"locked":"part of Windows"}]}
			"""#))
		server.on("POST /api/desktop/kill", .json(200, #"{"ok":true}"#))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let list = try await DesktopAPI(api).processes()
		#expect(list.map(\.name) == ["PathOfExile", "csrss"])
		#expect(list[0].cpu == 31.5 && list[1].locked == "part of Windows")
		try await DesktopAPI(api).end(pid: 10, name: "PathOfExile")
		let body = try #require(server.requests("POST /api/desktop/kill").first?.body)
		struct Sent: Decodable, Equatable { let pid: Int, name: String }
		#expect(try JSONDecoder().decode(Sent.self, from: body) == Sent(pid: 10, name: "PathOfExile"))
	}

	@Test func busiestFirstAndFilteredByNameOrWindow() {
		let p = { (pid: Int, name: String, title: String?, mb: Int, cpu: Double?) in
			DesktopAPI.Process(pid: pid, name: name, title: title, mb: mb, cpu: cpu, locked: nil)
		}
		let list = [p(1, "idle", nil, 10, 0), p(2, "game", "Path of Exile 2", 5000, 40), p(3, "new", nil, 900, nil), p(4, "chrome", nil, 800, 40)]
		#expect(ProcessesModel.shown(list, matching: "").map(\.pid) == [2, 4, 1, 3], "cpu, then memory; unknown cpu last")
		#expect(ProcessesModel.shown(list, matching: "exile").map(\.pid) == [2], "found by its window title")
	}

	@Test func aStillScreenIsAskedLessOften() {
		#expect(DesktopModel.wait(still: 0, full: false) == .milliseconds(500))
		#expect(DesktopModel.wait(still: 1, full: false) == .seconds(1))
		#expect(DesktopModel.wait(still: 9, full: false) == .seconds(2), "never slower than every 2 s")
		#expect(DesktopModel.wait(still: 0, full: true) == .milliseconds(300))
	}

	@Test func theCardSettlesInTheNearestCornerAndStaysOnScreen() {
		let size = CGSize(width: 390, height: 844)
		#expect(DesktopOverlay.corner(for: CGPoint(x: 50, y: 100), in: size) == .topLeading)
		#expect(DesktopOverlay.corner(for: CGPoint(x: 300, y: 700), in: size) == .bottomTrailing)
		#expect(DesktopOverlay.clamp(2000, screen: 390) == 366)
		#expect(DesktopOverlay.clamp(10, screen: 390) == 140)
	}
}
