import Foundation
import Testing

@testable import Guildhall

/// Another pane of the session's tab (a backlog beside the chat), and the Backlog key.
@MainActor
struct TerminalPaneTests {
	static let backlog = "02C53F18-0000-4000-8000-000000000002"
	static let backlogScreen = TerminalGridTests.screen([[(0, "P1  B-01  bug  Reset emails", 0)]])

	static func text(_ m: TerminalModel) -> String? { m.grid.map(TerminalLines.plainText) }

	@Test func pickingAPaneReadsThatPaneAndNotTheChat() async throws {
		let backend = FakeTerminalBackend()
		await backend.setPaneScreen(Self.backlogScreen, for: Self.backlog)
		let m = TerminalModelTests.model(backend)
		await m.refresh()
		#expect(Self.text(m)?.contains("B-01") == false)
		m.pane = Self.backlog
		// The chat's screen is dropped at once, never shown under the backlog's chip.
		#expect(m.grid == nil)
		await m.refresh()
		#expect(Self.text(m)?.contains("Reset emails") == true)
		m.pane = nil
		await m.refresh()
		#expect(Self.text(m)?.contains("B-01") == false)
		// The switch starts its own read too, so only which panes and the last one are fixed.
		let read = await backend.panesRead
		#expect(read.contains(Self.backlog))
		#expect(read.last == .some(nil))
	}

	@Test func aReadForThePaneThatWasLeftIsNotDrawn() async throws {
		// A slow read of the chat lands after the backlog was picked: drawing it would show
		// the chat under the backlog's chip until the next poll.
		let backend = FakeTerminalBackend()
		await backend.setPaneScreen(Self.backlogScreen, for: Self.backlog)
		await backend.setScreenDelay(.milliseconds(200))
		let m = TerminalModelTests.model(backend)
		let slow = Task { await m.refresh() }
		try await Task.sleep(for: .milliseconds(50))
		m.pane = Self.backlog
		await slow.value
		#expect(Self.text(m)?.contains("B-01") != false, "the chat's late read was drawn")
	}

	@Test func aTapInThePaneClicksThatCellAndLooksAgain() async throws {
		let backend = FakeTerminalBackend()
		await backend.setPaneScreen(Self.backlogScreen, for: Self.backlog)
		let m = TerminalModelTests.model(backend)
		m.pane = Self.backlog
		await m.refresh()
		let before = await backend.screenCalls
		await m.click(row: 0, col: 4)
		let clicks = await backend.clicks
		#expect(clicks.map(\.pane) == [Self.backlog])
		#expect(clicks.map { [$0.row, $0.col] } == [[0, 4]])
		#expect(await backend.screenCalls > before, "no look after the tap")
	}

	@Test func theChatIsNeverClicked() async throws {
		let backend = FakeTerminalBackend()
		let m = TerminalModelTests.model(backend)
		await m.click(row: 3, col: 3)
		#expect(await backend.clicks.isEmpty)
	}

	@Test func aBacklogCommandKeepsWhatWasBeingTyped() async throws {
		let backend = FakeTerminalBackend()
		let m = TerminalModelTests.model(backend)
		m.draft = "half a message"
		await m.run("/backlog-view panel")
		#expect(await backend.sends.map(\.text) == ["/backlog-view panel"])
		#expect(m.draft == "half a message")
	}

	/// The tab that was reported: three projects' terminals, the Apple TV session's backlog
	/// last in tab order.
	static let sharedTab = [
		TerminalPane(surface: "epg", title: "~/projects/epg", dir: "/TEST-ONLY/epg"),
		TerminalPane(surface: "tv", title: "~/projects/tv", dir: "/TEST-ONLY/tv"),
		TerminalPane(surface: "chat", title: "TEST-ONLY spike", dir: "/TEST-ONLY/appletv"),
		TerminalPane(surface: "shell", title: "shell", dir: "/TEST-ONLY/epg"),
		TerminalPane(surface: "bl", title: "Backlog", dir: "/TEST-ONLY/appletv"),
	]

	@Test func theSessionsOwnBacklogSitsBesideTheChat() {
		let (mine, others) = PaneStrip.arrange(Self.sharedTab, own: "chat")
		#expect(mine.map(\.surface) == ["bl"])
		#expect(others.map(\.surface) == ["epg", "tv", "shell"])
		#expect(PaneStrip.backlog(of: Self.sharedTab, own: "chat")?.surface == "bl")
		#expect(mine[0].chipName(own: Self.sharedTab[2]) == "Backlog")
	}

	@Test func anotherProjectsBacklogIsNamedAndNotTheKeys() {
		// From the epg session the same backlog is someone else's.
		let (mine, others) = PaneStrip.arrange(Self.sharedTab, own: "epg")
		#expect(mine.map(\.surface) == ["shell"])
		#expect(others.map(\.surface) == ["tv", "chat", "bl"])
		#expect(PaneStrip.backlog(of: Self.sharedTab, own: "epg") == nil)
		#expect(Self.sharedTab[4].chipName(own: Self.sharedTab[0]) == "Backlog · appletv")
	}

	@Test func aServerThatSaysNothingOfFoldersKeepsTheOldStrip() {
		let bare = Self.sharedTab.map { TerminalPane(surface: $0.surface, title: $0.title) }
		let (mine, others) = PaneStrip.arrange(bare, own: "chat")
		#expect(mine.isEmpty)
		#expect(others.map(\.surface) == ["epg", "tv", "shell", "bl"])
		#expect(PaneStrip.backlog(of: bare, own: "chat")?.surface == "bl")
		#expect(bare[4].chipName(own: bare[2]) == "Backlog")
	}

	@Test func theKeyIsOfferedWhereTheProjectHasTheCommandOrAPaneIsOpen() {
		let cmd = SlashCommand(name: "backlog", description: "", scope: "plugin")
		let other = SlashCommand(name: "compact", description: "", scope: "built-in")
		#expect(BacklogKey.offered(commands: [cmd, other], pane: nil))
		#expect(!BacklogKey.offered(commands: [other], pane: nil))
		#expect(!BacklogKey.offered(commands: nil, pane: nil))
		#expect(BacklogKey.offered(commands: nil, pane: TerminalPane(surface: Self.backlog, title: "backlog")))
		#expect(TerminalPane(surface: "x", title: "Backlog · guildhall").isBacklog)
		#expect(!TerminalPane(surface: "x", title: "~/projects/guildhall").isBacklog)
	}
}
