import Foundation
import Testing

@testable import Guildhall

/// Reading `/api/transcript` pages tolerantly, and folding them into rows.
struct HistoryDecodingTests {
	static func page(_ json: String) throws -> TranscriptPage {
		try JSONDecoder().decode(TranscriptPage.self, from: Data(json.utf8))
	}

	@Test func decodesEveryKnownKind() throws {
		let page = try Self.page(#"""
			{"entries":[
			 {"at":"2026-11-26T10:00:00.123Z","role":"user","kind":"text","text":"fix it","line":42,"queued":true},
			 {"at":"","role":"assistant","kind":"thinking","text":"hmm"},
			 {"at":"","role":"assistant","kind":"tool","text":"src/a.ts","tool":"Edit","id":"t1","before":"old","after":"new"},
			 {"at":"","role":"user","kind":"result","text":"updated","for":"t1","error":true},
			 {"at":"","role":"user","kind":"image","text":"","image":"100:0","for":"t1"},
			 {"at":"","role":"assistant","kind":"text","text":"done"}
			],"cursor":512,"size":4096,"end":4000}
			"""#)
		#expect(page.cursor == 512)
		#expect(page.size == 4096)
		#expect(page.end == 4000)
		#expect(page.entries.map(\.kind) == [.text, .thinking, .tool, .result, .image, .text])
		let you = page.entries[0]
		#expect(you.role == .user && you.queued && you.line == 42)
		#expect(you.date != nil)
		let call = page.entries[2]
		#expect(call.tool == "Edit" && call.id == "t1" && call.before == "old" && call.after == "new")
		#expect(page.entries[3].for == "t1" && page.entries[3].error)
		#expect(page.entries[4].image == "100:0")
	}

	/// A newer server's kind costs nothing: it is kept as `.other`, and the page around
	/// it decodes. A malformed entry (no kind) is skipped, not fatal.
	@Test func unknownKindAndBrokenEntryDoNotFailThePage() throws {
		let page = try Self.page(#"""
			{"entries":[
			 {"role":"assistant","kind":"text","text":"before"},
			 {"role":"assistant","kind":"hologram","text":"from the future","sparkle":3},
			 {"role":"assistant","text":"no kind at all"},
			 17,
			 {"role":"robot","kind":"text","text":"after","line":"not a number","error":"yes"}
			],"cursor":null,"size":10}
			"""#)
		#expect(page.entries.count == 3)
		#expect(page.entries[1].kind == .other("hologram"))
		#expect(page.entries[2].role == .other("robot"))
		#expect(page.entries[2].line == nil)
		#expect(page.entries[2].error == false)
		#expect(page.cursor == nil)
		#expect(page.end == nil)
	}

	@Test func updateIsEntriesOrReset() throws {
		#expect(try TranscriptUpdate.decode(Data(#"{"reset":true}"#.utf8)) == .reset)
		let update = try TranscriptUpdate.decode(Data(#"{"entries":[{"role":"assistant","kind":"text","text":"hi"}],"end":99}"#.utf8))
		guard case .entries(let entries, let end) = update else { Issue.record("not entries"); return }
		#expect(end == 99)
		#expect(entries.first?.text == "hi")
		#expect(throws: (any Error).self) { try TranscriptUpdate.decode(Data(#"{"entries":[]}"#.utf8)) }
	}

	// MARK: pairing

	static func call(_ id: String?, _ tool: String = "Bash", text: String = "ls") -> TranscriptEntry {
		TranscriptEntry(role: .assistant, kind: .tool, text: text, tool: tool, id: id)
	}
	static func result(for id: String?, _ text: String, error: Bool = false) -> TranscriptEntry {
		TranscriptEntry(role: .user, kind: .result, text: text, for: id, error: error)
	}
	static func say(_ text: String, _ role: TranscriptEntry.Role = .assistant) -> TranscriptEntry {
		TranscriptEntry(role: role, kind: .text, text: text)
	}

	/// Results pair with their call by id even when the file interleaves them out of
	/// order; one with no `for` falls to the next call with no id, as the browser does.
	@Test func resultsPairWithTheirCallById() throws {
		let entries = [
			Self.say("go", .user),
			Self.call("a"), Self.call("b", "Read", text: "x.txt"),
			Self.result(for: "b", "contents of x"),
			Self.result(for: "a", "boom", error: true),
			Self.call(nil, "Grep"), Self.result(for: nil, "3 matches"),
			Self.say("ok"),
		]
		let rows = TranscriptLayout.rows(entries, page: "p")
		#expect(rows.count == 3)
		guard case .run(let steps) = rows[1].content else { Issue.record("no run"); return }
		#expect(steps.map(\.call.id) == ["a", "b", nil])
		#expect(steps.map { $0.result?.text } == ["boom", "contents of x", "3 matches"])
		#expect(steps[0].failed && !steps[1].failed)
		#expect(steps[1].label == "Read(x.txt)")
		#expect(rows.map(\.id) == ["p-0", "p-1", "p-2"])
	}

	@Test func imagesGoUnderTheRunThatReadThemAndPastedOnesStandAlone() {
		let entries = [
			Self.call("r", "Read", text: "/tmp/shots/shot.png"),
			TranscriptEntry(role: .user, kind: .image, image: "10:0", for: "r"),
			Self.result(for: "r", "read"),
			TranscriptEntry(role: .user, kind: .image, image: "20:0"),
			TranscriptEntry(role: .user, kind: .image, image: nil),
		]
		let rows = TranscriptLayout.rows(entries, page: "p").map(\.content)
		#expect(rows.count == 3)
		guard case .run = rows[0] else { Issue.record("no run first"); return }
		#expect(rows[1] == .image(ref: "10:0", caption: "Read (shot.png)", pasted: false))
		#expect(rows[2] == .image(ref: "20:0", caption: nil, pasted: true))
	}

	@Test func insertedMessagesAreNoticesAndCommandsAreShownAsTyped() {
		let rows = TranscriptLayout.rows([
			Self.say("<task-notification><summary>tests passed</summary></task-notification>", .user),
			Self.say("<command-name>/compact</command-name><command-args>short</command-args>", .user),
			Self.say("[Request interrupted by user]", .user),
			TranscriptEntry(role: .assistant, kind: .other("hologram"), text: "shown plainly"),
			TranscriptEntry(role: .assistant, kind: .other("empty")),
		], page: "p").map(\.content)
		#expect(rows == [
			.notice("background task — tests passed"),
			.you(text: "/compact short", date: nil, queued: false),
			.notice("interrupted"),
			.other("shown plainly"),
		])
	}

	@Test func everyRowSaysWhenAndEachDayIsMarkedOnce() throws {
		var utc = Calendar(identifier: .gregorian)
		utc.timeZone = try #require(TimeZone(identifier: "UTC"))
		func at(_ s: String, _ kind: TranscriptEntry.Kind) -> TranscriptEntry {
			TranscriptEntry(at: s, role: .assistant, kind: kind, text: "x", tool: "Bash")
		}
		let older = TranscriptLayout.rows([at("2026-12-20T23:50:00.000Z", .text)], page: "a")
		let newer = TranscriptLayout.rows([
			at("2026-12-20T23:58:00.000Z", .thinking),
			at("2026-12-20T23:59:00.000Z", .tool),
			at("2026-12-21T00:01:00.000Z", .tool),
			at("", .thinking),
			at("2026-12-21T00:02:00Z", .text),
		], page: "b")
		let rows = TranscriptLayout.marked(older + newer, calendar: utc)
		let first = try #require(ISO8601DateFormatter().date(from: "2026-12-20T23:59:00Z"))
		#expect(rows[2].date == first, "a run is timed by its first step")
		#expect(rows.map { $0.day != nil } == [true, false, false, false, true], "a day spanning pages is marked once; a row with no time marks nothing")

		let now = try #require(ISO8601DateFormatter().date(from: "2026-12-21T12:00:00Z"))
		#expect(HistoryTime.day(now, now: now, calendar: utc) == "Today")
		#expect(HistoryTime.day(first, now: now, calendar: utc) == "Yesterday")
	}

	@Test func mcpToolNamesLoseThePlumbing() {
		#expect(TranscriptText.toolName("mcp__claude-in-chrome__javascript_tool") == "javascript tool")
		#expect(TranscriptText.toolName("Bash") == "Bash")
		#expect(TranscriptText.toolName(nil) == "tool")
	}

	@Test func markdownBlocksKeepHeadingsAndCode() {
		let blocks = MarkdownBlock.parse("## TL;DR\nIt **works**.\n- one\n- two\n```swift\nlet x = 1\n```\nafter")
		#expect(blocks == [
			.heading(level: 2, text: "TL;DR"),
			.prose("It **works**.\n• one\n• two"),
			.code("let x = 1"),
			.prose("after"),
		])
		#expect(MarkdownBlock.parse("```\ncut off") == [.code("cut off")])
	}

	/// List markers become bullets, nested ones keep their indent, and bold at the start
	/// of a line (`**x**`) or a marker inside code is not mistaken for one.
	@Test func listMarkersBecomeBullets() {
		#expect(MarkdownBlock.parse("* top\n  - nested\n**bold** line") == [.prose("• top\n  • nested\n**bold** line")])
		#expect(MarkdownBlock.parse("```\n- kept\n```") == [.code("- kept")])
	}

	/// What Copy puts on the pasteboard: no markup, code untouched, the blocks apart.
	@Test func copiesARepliesWordsWithoutMarkup() {
		let reply = "## TL;DR\nIt **works**, see `x`.\n- one\n```swift\nlet **x** = 1\n```"
		#expect(MarkdownBlock.plainText(reply) == "TL;DR\n\nIt works, see x.\n• one\n\nlet **x** = 1")
		#expect(MarkdownBlock.codeBlocks(reply) == ["let **x** = 1"])
		#expect(MarkdownBlock.codeBlocks("no code here").isEmpty)
		#expect(MarkdownBlock.plainText("See [the docs](https://example.com/d) now.") == "See the docs (https://example.com/d) now.")
	}
}
