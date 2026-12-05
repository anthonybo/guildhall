import Foundation
import Testing

@testable import Guildhall

/// Links in the terminal and in replies. The first group is `src/links.test.ts` case for
/// case, so the phone and the browser agree on what is a link.
struct LinkTests {
	static func hrefs(_ s: String) -> [String] { Links.find(s).map(\.url.absoluteString) }

	@Test func theBrowsersRules() {
		#expect(Self.hrefs("open http://willow.local/ now") == ["http://willow.local/"])
		#expect(Self.hrefs("Try http://willow.local/.") == ["http://willow.local/"], "the full stop is the sentence's")
		#expect(Self.hrefs("(see https://example.com/a).") == ["https://example.com/a"])
		#expect(Self.hrefs(#""https://example.com/b","#) == ["https://example.com/b"])
		#expect(Self.hrefs("http://example.com/wiki/Foo_(bar)") == ["http://example.com/wiki/Foo_"], "brackets end a link, deliberately")
		#expect(Self.hrefs("http://a.test/1 and http://b.test/2") == ["http://a.test/1", "http://b.test/2"])
		#expect(Self.hrefs("http://").isEmpty && Self.hrefs("see https://.").isEmpty)
		#expect(Self.hrefs("nothing here").isEmpty)
	}

	@Test func aReplysBareAddressBecomesALinkAndAMarkdownOneIsKept() {
		let a = MarkdownBlock.inline("PR at https://example.test/pr/7. Docs [here](https://example.test/docs).")
		let links = a.runs.compactMap { run in run.link.map { (String(a[run.range].characters), $0.absoluteString) } }
		#expect(links.map(\.0) == ["https://example.test/pr/7", "here"])
		#expect(links.map(\.1) == ["https://example.test/pr/7", "https://example.test/docs"])
		// Copying still gives each address once.
		#expect(MarkdownBlock.plainText("PR at https://example.test/pr/7.") == "PR at https://example.test/pr/7.")
	}

	/// The drawn lines of a screen, links marked.
	static func render(_ rows: [[(Int, String, Int)]], columns: Int, wrapped: Bool = false) throws -> (lines: [TerminalLine], urls: [URL]) {
		let grid = try #require(try TerminalGrid.decode(TerminalGridTests.screen(rows, columns: columns)))
		return TerminalRender.render(grid, wrapped: wrapped)
	}

	static func linked(_ line: TerminalLine) -> [(String, String)] {
		guard let a = line.attributed else { return [] }
		return a.runs.compactMap { run in run.link.map { (String(a[run.range].characters), $0.absoluteString) } }
	}

	@Test func aLinkOnTheScreenIsTappable() throws {
		let (lines, urls) = try Self.render([[(0, "Opened https://example.test/pull/12 for you.", 0)]], columns: 60)
		#expect(Self.linked(lines[0]).map(\.0) == ["https://example.test/pull/12"])
		#expect(urls.map(\.absoluteString) == ["https://example.test/pull/12"])
	}

	@Test func aLinkThatRunsOffTheEdgeOpensWholeFromEitherHalf() throws {
		// 20 columns: the address fills row 0 to the edge and carries on for two rows.
		let rows: [[(Int, String, Int)]] = [
			[(0, "see https://example.", 0)],
			[(0, "test/a/very/long/pat", 0)],
			[(0, "h?x=1 then more", 0)],
		]
		let whole = "https://example.test/a/very/long/path?x=1"
		for wrapped in [false, true] {
			let (lines, urls) = try Self.render(rows, columns: 20, wrapped: wrapped)
			#expect(urls.map(\.absoluteString) == [whole], "wrapped \(wrapped)")
			#expect(Self.linked(lines[0]).map(\.1) == [whole])
			#expect(Self.linked(lines[1]).map(\.0) == ["test/a/very/long/pat"])
			#expect(Self.linked(lines[1]).map(\.1) == [whole])
			#expect(Self.linked(lines[2]).map(\.0) == ["h?x=1"], "the prose after it is not the link's")
			// Each line's own long-press menu: a press on any part offers the whole address.
			#expect(lines.map { $0.links.map(\.absoluteString) } == [[whole], [whole], [whole]])
		}
	}

	/// The rows a real 84-column session drew (2026-11-28): Claude Code wraps the link
	/// itself and indents the rest to match, so "copy" gave "…/the/edge?te".
	@Test func aLinkClaudeCodeWrappedOpensWholeFromEitherHalf() throws {
		let whole = "https://example.com/guildhall/a/deliberately/long/path/so/it/runs/past/the/edge?test=wrap&from=phone"
		let reply = "  " + whole.prefix(82)
		#expect(reply.count == 84)
		for wrapped in [false, true] {
			let (lines, urls) = try Self.render([[(0, String(reply), 0)], [(0, "  st=wrap&from=phone", 0)]], columns: 84, wrapped: wrapped)
			#expect(urls.map(\.absoluteString) == [whole], "a reply, wrapped \(wrapped)")
			#expect(Self.linked(lines[1]).map(\.0) == ["st=wrap&from=phone"], "the indent is not the link's")
			#expect(lines.map { $0.links.map(\.absoluteString) } == [[whole], [whole]])
		}
		// The prompt box: wrapped one column early, padded with a space, indented under "❯ ".
		let typed = "❯ " + whole.prefix(81) + " "
		let (lines, urls) = try Self.render([[(0, String(typed), 0)], [(0, "  " + whole.dropFirst(81), 0)]], columns: 84)
		#expect(urls.map(\.absoluteString) == [whole], "the prompt box")
		#expect(lines.map { $0.links.map(\.absoluteString) } == [[whole], [whole]])
	}

	@Test func anIndentedRowAfterALinkIsNotJoinedUnlessItLinesUp() throws {
		let link = "https://example.test/" + String(repeating: "a", count: 61)
		// Ends at the edge, but the next row is indented deeper: a nested bullet, not the rest.
		let (_, urls) = try Self.render([[(0, "  " + link, 0)], [(0, "    next item", 0)]], columns: 84)
		#expect(urls.map(\.absoluteString) == [link])
		// At column 0 a row one short of the edge is not full.
		let (_, flush) = try Self.render([[(0, String(link.prefix(83)), 0)], [(0, "next", 0)]], columns: 84)
		#expect(flush.map(\.absoluteString) == [String(link.prefix(83))])
	}

	@Test func aLinkThatEndsShortOfTheEdgeIsNotJoinedToTheNextRow() throws {
		let (lines, urls) = try Self.render([[(0, "at https://example.test/", 0)], [(0, "next", 0)]], columns: 40)
		#expect(urls.map(\.absoluteString) == ["https://example.test/"])
		#expect(Self.linked(lines[1]).isEmpty)
	}
}
