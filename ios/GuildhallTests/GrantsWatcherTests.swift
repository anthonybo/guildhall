import Foundation
import Testing

@testable import Guildhall

/// The home screen's banner and badge for control requests: read from every complete
/// computer while the home screen is in front, and never in a way that resends a refused
/// password. Against stub servers, through real `SettingsStore` and `Connections`.
@MainActor @Suite(.serialized)
struct GrantsWatcherTests {
	let suite = "dev.guildhall.app.tests.\(UUID().uuidString)"
	let keychain = Keychain(service: "dev.guildhall.app.tests.\(UUID().uuidString)")
	var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

	private func cleanUp() {
		defaults.removePersistentDomain(forName: suite)
		for account in (try? keychain.accounts()) ?? [] { try? keychain.delete(account) }
	}

	final class Badges: @unchecked Sendable {
		private let lock = NSLock()
		private var set: [Int] = []
		func record(_ n: Int) { lock.withLock { set.append(n) } }
		var all: [Int] { lock.withLock { set } }
	}

	/// Settings with these computers, each named, with both codes unless `control` is empty.
	private func settings(_ computers: [(name: String, server: StubServer, control: String)]) -> SettingsStore {
		let settings = SettingsStore(defaults: defaults, keychain: keychain)
		let blank = settings.current.id
		for (i, c) in computers.enumerated() {
			let computer = settings.add(address: c.server.base.absoluteString, name: c.name)
			settings.setPasscode("1234", for: computer.id)
			settings.setControlPassword(c.control, for: computer.id)
			if i == 0 { settings.select(computer.id) }
		}
		settings.remove(blank)
		return settings
	}

	/// A watcher over the app's `Connections`, every API on the stub session, polling
	/// every few milliseconds instead of 10 s.
	private func watcher(badges: Badges = Badges()) -> (GrantsWatcher, Connections) {
		let connections = Connections { c in
			GuildhallAPI(client: c.client, store: MemorySidStore("TEST-ONLY-sid"), session: StubServer.session(), viewConfirmed: true)
		}
		let watcher = GrantsWatcher(make: { link in
			GrantsModel(api: GrantsAPI(connections.api(link)), interval: .milliseconds(5)) { _ in try await Task.sleep(for: .milliseconds(5)) }
		}, setBadge: { badges.record($0) })
		return (watcher, connections)
	}

	static func pending(id: String, code: String) -> String {
		#"{"id":"\#(id)","from":"192.0.2.7","label":"mac-mini","code":"\#(code)","minutes":60,"ageMs":1000}"#
	}

	static let list = GrantsModelTests.list

	@Test func bannerShowsWhatWaitsOnEitherComputerAndGoesWhenNothingDoes() async throws {
		defer { cleanUp() }
		let mac = StubServer(), pc = StubServer()
		mac.on(Self.list, .json(200, #"{"pending":[],"active":[]}"#))
		pc.on(Self.list, GrantsModelTests.grants(pending: [Self.pending(id: "p1", code: "4821"), Self.pending(id: "p2", code: "1357")]))
		let settings = settings([("Mac", mac, "TEST-ONLY-control"), ("PC", pc, "TEST-ONLY-control")])
		let badges = Badges()
		let (watcher, _) = watcher(badges: badges)
		#expect(watcher.lines.isEmpty)

		watcher.watch(settings.grantConnections)
		watcher.setActive(true)
		watcher.setVisible(true)
		try await GrantsModelTests.until("both of the PC's requests") { watcher.count == 2 }
		#expect(watcher.lines.map { GrantsWatcher.words(for: $0) } == [
			"PC: a computer asks for control — code 4821",
			"PC: a computer asks for control — code 1357",
		])
		await watcher.publishBadge()
		await watcher.publishBadge()
		#expect(badges.all == [2], "set once, when it changed")

		// Answered on the PC: the next read empties it, and the banner goes.
		pc.on(Self.list, GrantsModelTests.grants())
		try await GrantsModelTests.until("nothing waiting") { watcher.lines.isEmpty }
		#expect(watcher.banner.shown.isEmpty)
		await watcher.publishBadge()
		#expect(badges.all == [2, 0])
		watcher.setVisible(false)
	}

	@Test func atMostThreeLinesThenHowManyMore() async throws {
		defer { cleanUp() }
		let mac = StubServer()
		let five = (1...5).map { Self.pending(id: "p\($0)", code: "100\($0)") }
		mac.on(Self.list, GrantsModelTests.grants(pending: five))
		let settings = settings([("Mac", mac, "TEST-ONLY-control")])
		let (watcher, _) = watcher()
		watcher.watch(settings.grantConnections)
		watcher.setActive(true)
		watcher.setVisible(true)
		try await GrantsModelTests.until("five") { watcher.count == 5 }
		#expect(watcher.banner.shown.map(\.request.code) == ["1001", "1002", "1003"])
		#expect(watcher.banner.more == 2)
		watcher.setVisible(false)
	}

	/// A line opens Control requests on its own computer, the screen a link opens.
	@Test func tappingALineOpensThatComputersRequests() async throws {
		defer { cleanUp() }
		let mac = StubServer(), pc = StubServer()
		mac.on(Self.list, GrantsModelTests.grants())
		pc.on(Self.list, GrantsModelTests.grants(pending: [Self.pending(id: "p1", code: "4821")]))
		let settings = settings([("Mac", mac, "TEST-ONLY-control"), ("PC", pc, "TEST-ONLY-control")])
		let (watcher, connections) = watcher()
		watcher.watch(settings.grantConnections)
		watcher.setActive(true)
		watcher.setVisible(true)
		try await GrantsModelTests.until("the PC's request") { watcher.count == 1 }
		watcher.setVisible(false)

		let line = try #require(watcher.lines.first)
		let router = AppRouter()
		router.show(GrantsWatcher.route(for: line))
		let pcComputer = try #require(settings.computers.first { $0.name == "PC" })
		#expect(router.path == [.grants(pcComputer.hostPort)])

		// And that route's screen shows the PC alone.
		guard case .grants(let focus)? = router.path.first else { Issue.record("not a grants route"); return }
		let board = GrantsBoard(settings: settings, connections: connections, focus: focus)
		#expect(board.shown.map(\.computer.id) == [pcComputer.id])
	}

	@Test func stopsInTheBackgroundAndUnderAnotherScreen() async throws {
		defer { cleanUp() }
		let mac = StubServer()
		mac.on(Self.list, GrantsModelTests.grants())
		let settings = settings([("Mac", mac, "TEST-ONLY-control")])
		let (watcher, _) = watcher()
		watcher.watch(settings.grantConnections)
		watcher.setActive(true)
		watcher.setVisible(true)
		try await GrantsModelTests.until("two reads") { mac.requests(Self.list).count >= 2 }

		watcher.setActive(false)
		#expect(!watcher.polling)
		try await Task.sleep(for: .milliseconds(50))
		let settled = mac.requests(Self.list).count
		try await Task.sleep(for: .milliseconds(100))
		#expect(mac.requests(Self.list).count == settled, "nothing read in the background")

		// Back in front: read at once.
		watcher.setActive(true)
		#expect(watcher.polling)
		try await GrantsModelTests.until("read on return") { mac.requests(Self.list).count > settled }

		// Under Control requests, which reads for itself.
		watcher.setVisible(false)
		#expect(!watcher.polling)
	}

	/// A refused password on the PC stops the PC and nothing else, and coming back to the
	/// home screen does not send it again. Only a cleared latch lets it read again.
	@Test func aRefusedComputerStopsAndStaysStopped() async throws {
		defer { cleanUp() }
		let mac = StubServer(), pc = StubServer()
		mac.on(Self.list, GrantsModelTests.grants(pending: [Self.pending(id: "m1", code: "2468")]))
		pc.on(Self.list, .json(401, #"{"error":"wrong control password"}"#), GrantsModelTests.grants())
		let settings = settings([("Mac", mac, "TEST-ONLY-control"), ("PC", pc, "TEST-ONLY-wrong")])
		let (watcher, connections) = watcher()
		watcher.watch(settings.grantConnections)
		watcher.setActive(true)
		watcher.setVisible(true)
		let pcModel = try #require(watcher.watched.first { $0.computer.name == "PC" }).model
		try await GrantsModelTests.until("the PC stopped") { pcModel.halted }
		try await GrantsModelTests.until("the Mac still read") { mac.requests(Self.list).count >= 3 }
		#expect(pc.requests(Self.list).count == 1)
		#expect(watcher.lines.map(\.request.code) == ["2468"])

		// Leaving and coming back, and the app going away and returning: still one try.
		watcher.setVisible(false)
		watcher.setVisible(true)
		watcher.setActive(false)
		watcher.setActive(true)
		watcher.watch(settings.grantConnections)
		try await Task.sleep(for: .milliseconds(150))
		#expect(pc.requests(Self.list).count == 1, "a refused password is never sent again from here")
		#expect(pcModel.halted)

		// Try again on another screen cleared the latch (and its one request was accepted):
		// the next return to the home screen reads the PC again.
		let pcLink = try #require(settings.grantConnections.first { $0.0.name == "PC" }).1
		await connections.api(pcLink).retry()
		watcher.setVisible(false)
		watcher.setVisible(true)
		try await GrantsModelTests.until("the PC read again") { pc.requests(Self.list).count >= 2 }
		try await GrantsModelTests.until("the PC live") { pcModel.status == .live }
		watcher.setVisible(false)
	}

	@Test func aComputerWithoutBothCodesIsNeverAsked() async throws {
		defer { cleanUp() }
		let mac = StubServer(), half = StubServer()
		mac.on(Self.list, GrantsModelTests.grants())
		half.on(Self.list, GrantsModelTests.grants(pending: [Self.pending(id: "h1", code: "9999")]))
		let settings = settings([("Mac", mac, "TEST-ONLY-control"), ("Half", half, "")])
		let (watcher, _) = watcher()
		watcher.watch(settings.grantConnections)
		watcher.setActive(true)
		watcher.setVisible(true)
		#expect(watcher.watched.map(\.computer.name) == ["Mac"])
		try await GrantsModelTests.until("the Mac read") { mac.requests(Self.list).count >= 2 }
		#expect(half.requests(Self.list).isEmpty)
		#expect(watcher.lines.isEmpty)
		watcher.setVisible(false)
	}
}
