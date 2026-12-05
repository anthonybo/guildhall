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
