import Foundation
import Testing
import UniformTypeIdentifiers

@testable import Guildhall

/// Where a picture's path goes in the draft, the chips, and the slash menu's rules,
/// against `FakeTerminalBackend`.
@MainActor
struct ComposerModelTests {
	static func model(_ backend: FakeTerminalBackend) -> TerminalModel {
		TerminalModel(sessionID: FakeTerminalBackend.sessionID, backend: backend) { _ in
			try await Task.sleep(for: .milliseconds(1))
		}
	}

	/// Wait until `done` holds, polling the main actor; fails after two seconds.
	static func until(_ what: Comment, _ done: () -> Bool) async throws {
		for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
		#expect(done(), what)
	}

	nonisolated static let png = try! ComposerImageTests.image(.png, width: 64, height: 48)

	// MARK: The path in the draft

	@Test(arguments: [
		("", "/u/a.png "),
		("look at", "look at /u/a.png "),
		("look at ", "look at /u/a.png "),
		("first /u/z.png ", "first /u/z.png /u/a.png "),
	])
	func pathIsInsertedAsTheBrowserDoes(_ draft: String, _ expected: String) {
		#expect(ComposerModel.insertPath("/u/a.png", into: draft) == expected)
	}

	@Test(arguments: [
		("/u/a.png ", ""),
		("look at /u/a.png ", "look at "),
		("look at /u/a.png", "look at"),
		("look /u/a.png and /u/b.png ", "look and /u/b.png "),
		("no path here", "no path here"),
	])
	func removingTakesThePathAndOneSpace(_ draft: String, _ expected: String) {
		#expect(ComposerModel.removePath("/u/a.png", from: draft) == expected)
	}

	@Test func aPictureUploadsAndItsPathGoesIntoTheDraft() async throws {
		let backend = FakeTerminalBackend()
		let m = Self.model(backend)
		m.draft = "what is wrong here?"
		m.composer.attach { Self.png }
		#expect(m.composer.busy)
		try await Self.until("attached") { !m.composer.busy }
		#expect(m.draft == "what is wrong here? /tmp/guildhall-uploads/fixture-1.jpg ")
		#expect(m.composer.attachments.map(\.state) == [.attached("/tmp/guildhall-uploads/fixture-1.jpg")])
		#expect(m.composer.attachments.first?.thumbnail != nil)
		#expect(await backend.uploads == [Self.png], "small and accepted: sent as it was")
	}

	@Test func picturesLandInTheOrderTheyWerePicked() async throws {
		let backend = FakeTerminalBackend()
		let m = Self.model(backend)
		// The first is slow to arrive (iCloud); it still goes first.
		m.composer.attach {
			try await Task.sleep(for: .milliseconds(150))
			return Self.png
		}
		m.composer.attach { Self.png }
		try await Self.until("both attached") { m.composer.attachments.count == 2 && !m.composer.busy }
		#expect(m.draft == "/tmp/guildhall-uploads/fixture-1.jpg /tmp/guildhall-uploads/fixture-2.jpg ")
	}

	@Test func aRefusedUploadLeavesTheDraftAlone() async throws {
		let backend = FakeTerminalBackend()
		await backend.setUploadErrors([.refused("that is not a PNG, JPEG, GIF or WebP image")])
		let m = Self.model(backend)
		m.draft = "hello"
		m.composer.attach { Self.png }
		try await Self.until("settled") { !m.composer.busy }
		#expect(m.draft == "hello")
		#expect(m.composer.attachments.map(\.state) == [.failed("that is not a PNG, JPEG, GIF or WebP image")])
		#expect(await backend.uploads.count == 1, "the model does not retry a refusal either")
	}

	@Test func somethingUnreadableNeverReachesTheServer() async throws {
		let backend = FakeTerminalBackend()
		let m = Self.model(backend)
		m.composer.attach { Data("not a picture".utf8) }
		try await Self.until("settled") { !m.composer.busy }
		#expect(m.composer.attachments.map(\.state) == [.failed(ImagePrep.Failure.notAnImage.message)])
		#expect(await backend.uploads.isEmpty)
	}

	@Test func removingAnAttachedPictureTakesItsPathOut() async throws {
		let m = Self.model(FakeTerminalBackend())
		m.draft = "see"
		m.composer.attach { Self.png }
		try await Self.until("attached") { !m.composer.busy }
		m.draft += "and fix it"
		let chip = try #require(m.composer.attachments.first)
		m.composer.remove(chip.id)
		#expect(m.draft == "see and fix it")
		#expect(m.composer.attachments.isEmpty)
	}

	@Test func aChipWhosePathWasSentOrDeletedGoes() async throws {
		let m = Self.model(FakeTerminalBackend())
		m.composer.attach { Self.png }
		try await Self.until("attached") { !m.composer.busy }
		m.composer.draftChanged(m.draft)
		#expect(m.composer.attachments.count == 1)
		m.draft = ""
		m.composer.draftChanged("")
		#expect(m.composer.attachments.isEmpty)
	}

	@Test func sendWaitsForAPictureOnItsWay() async throws {
		let backend = FakeTerminalBackend()
		let m = Self.model(backend)
		m.draft = "look"
		m.composer.attach {
			try await Task.sleep(for: .milliseconds(200))
			return Self.png
		}
		await m.send()
		#expect(await backend.sends.isEmpty, "sent without the picture's path")
		#expect(m.draft == "look")
		try await Self.until("attached") { !m.composer.busy }
		await m.send()
		#expect(await backend.sends.map(\.text) == ["look /tmp/guildhall-uploads/fixture-1.jpg "])
	}

	// MARK: Slash commands

	@Test(arguments: [
		("/", ""),
		("/comp", "comp"),
		("/plugin:Ex", "plugin:Ex"),
	])
	func theMenuIsOpenWhileACommandIsBeingWritten(_ draft: String, _ query: String) {
		#expect(SlashMenuRules.query(in: draft) == query)
	}

	@Test(arguments: ["", "clear", " /clear", "/clear now", "/clear "])
	func andClosedOtherwise(_ draft: String) {
		#expect(SlashMenuRules.query(in: draft) == nil)
	}

	@Test func filteringIsTheBrowsersSubstringMatchInTheServersOrder() {
		let all = FakeTerminalBackend.commandFixture
		#expect(SlashMenuRules.matches(all, query: "").map(\.name) == all.map(\.name))
		#expect(SlashMenuRules.matches(all, query: "EXAMPLE").map(\.name) == ["example-review", "example-skill", "plugin:Example-Tool"])
		// A match inside the name, not only at its start, and no reordering by where.
		#expect(SlashMenuRules.matches(all, query: "e").map(\.name) == ["clear", "example-review", "example-skill", "plugin:Example-Tool"])
		#expect(SlashMenuRules.matches(all, query: "view").map(\.name) == ["example-review"])
		#expect(SlashMenuRules.matches(all, query: "zzz").isEmpty)
		let many = (0..<60).map { SlashCommand(name: "cmd\($0)", description: "", scope: "user") }
		#expect(SlashMenuRules.matches(many, query: "cmd").count == 40)
		#expect(SlashMenuRules.count(shown: 3, of: 5) == "3 of 5")
		#expect(SlashMenuRules.count(shown: 5, of: 5) == "5 commands")
	}

	@Test(arguments: [
		("/", "/compact "),
		("/com", "/compact "),
		("please /com", "please /compact "),
		("please ", "please /compact "),
		("a/b", "a/b/compact "),
	])
	func pickingCompletesRatherThanReplaces(_ draft: String, _ expected: String) {
		#expect(SlashMenuRules.insert("compact", into: draft) == expected)
	}

	@Test func commandsAreFetchedOnceWhenTheMenuFirstOpens() async throws {
		let backend = FakeTerminalBackend()
		let m = Self.model(backend)
		m.composer.draftChanged("hello")
		#expect(await backend.commandCalls == 0, "not before a slash is typed")
		m.draft = "/"
		m.composer.draftChanged("/")
		try await Self.until("loaded") { m.composer.commands != nil }
		for typed in ["/c", "/co", "/com", "", "/"] { m.composer.draftChanged(typed) }
		try await Task.sleep(for: .milliseconds(50))
		#expect(await backend.commandCalls == 1)
		#expect(m.composer.menu(for: "/com")?.map(\.name) == ["compact"])
		m.draft = "/com"
		m.composer.pick(try #require(m.composer.menu(for: "/com")?.first))
		#expect(m.draft == "/compact ")
		#expect(m.composer.menu(for: m.draft) == nil, "the argument has started; the menu closes")
	}

	@Test func aFailedListIsAskedAgainOnlyWhenTheMenuReopens() async throws {
		let backend = FakeTerminalBackend()
		await backend.setCommands([], error: .transient("Could not reach guildhall."))
		let m = Self.model(backend)
		m.composer.draftChanged("/")
		try await Self.until("failed") { m.composer.commandsError != nil }
		for typed in ["/c", "/co"] { m.composer.draftChanged(typed) }
		try await Task.sleep(for: .milliseconds(50))
		#expect(await backend.commandCalls == 1, "not once per keystroke")
		await backend.setCommands(FakeTerminalBackend.commandFixture)
		m.composer.draftChanged("")
		m.composer.draftChanged("/")
		try await Self.until("loaded") { m.composer.commands != nil }
		#expect(await backend.commandCalls == 2)
	}

	// MARK: The full list behind the slash button

	@Test func theListIsGroupedBuiltInYoursPluginsProjectInTheServersOrder() {
		let all = FakeTerminalBackend.commandFixture + [
			SlashCommand(name: "my-command", description: "", scope: "user"),
			SlashCommand(name: "future-1", description: "", scope: "workspace"),
			SlashCommand(name: "blank", description: "", scope: ""),
			SlashCommand(name: "future-2", description: "", scope: "workspace"),
		]
		let sections = SlashMenuRules.sections(all, search: "")
		#expect(sections.map(\.title) == ["Built In", "Your Skills and Commands", "Plugins", "This Project", "Workspace", "Other"])
		#expect(sections.map { $0.commands.map(\.name) } == [
			["clear", "compact"],
			["example-skill", "my-command"],
			["plugin:Example-Tool"],
			["example-review"],
			["future-1", "future-2"],
			["blank"],
		])
		#expect(sections.flatMap(\.commands).count == all.count, "nothing dropped")
	}

	@Test func searchingMatchesNameOrDescriptionAndDropsEmptyGroups() {
		let all = FakeTerminalBackend.commandFixture
		let names = { (q: String) in SlashMenuRules.sections(all, search: q).flatMap(\.commands).map(\.name) }
		#expect(names("SUMMARIZE") == ["compact"], "by description, any case")
		#expect(names("/comp") == ["compact"], "a habitual slash is ignored")
		#expect(names("  review ") == ["example-review"])
		#expect(SlashMenuRules.sections(all, search: "example").map(\.title) == ["Your Skills and Commands", "Plugins", "This Project"])
		#expect(SlashMenuRules.sections(all, search: "zzz").isEmpty)
		let many = (0..<60).map { SlashCommand(name: "cmd\($0)", description: "", scope: "user") }
		#expect(SlashMenuRules.sections(many, search: "").first?.commands.count == 60, "no row limit here")
	}

	@Test(arguments: [
		("", "/compact "),
		("/com", "/compact "),
		("please", "please /compact "),
		("please ", "please /compact "),
		("explain /com", "explain /compact "),
		("/", "/compact "),
		// A path is not a half-typed command: it stays, and the command goes after it.
		("look at /tmp/foo.txt", "look at /tmp/foo.txt /compact "),
		("/Users/me/shot.png", "/Users/me/shot.png /compact "),
	])
	func pickingFromTheListKeepsAWordApart(_ draft: String, _ expected: String) {
		#expect(SlashMenuRules.insertFromList("compact", into: draft) == expected)
	}

	@Test func theListLoadsOnOpenAndPicksIntoTheDraft() async throws {
		let backend = FakeTerminalBackend()
		let m = Self.model(backend)
		#expect(m.composer.sections(search: "").isEmpty, "nothing before it loads")
		await m.composer.loadCommands()
		#expect(m.composer.sections(search: "").count == 4)
		m.draft = "tidy up"
		m.composer.pickFromList(try #require(m.composer.sections(search: "compact").first?.commands.first))
		#expect(m.draft == "tidy up /compact ")
	}
}
