import Foundation
import Testing
import UIKit

@testable import Guildhall

/// Decoding `/api/screen` and turning it into lines (ios/API.md §3). Fixtures are
/// hand-built in the shape of the server's own (`src/serve.control.test.ts`,
/// `src/reflow.test.ts`), with no real conversations in them.
struct TerminalGridTests {
	/// A screen from rows of (column, text, style) runs, as src/reflow.test.ts builds them.
	static func screen(_ rows: [[(Int, String, Int)]], columns: Int = 40, styles: String = #"[{"id":0}]"#, extra: String = "") -> Data {
		var spans: [String] = []
		for (r, runs) in rows.enumerated() {
			for (c, text, s) in runs {
				let t = String(data: try! JSONEncoder().encode(text), encoding: .utf8)!
				spans.append(#"{"row":\#(r),"column":\#(c),"style_id":\#(s),"text":\#(t)}"#)
			}
		}
		return Data(##"{"render_grid":{"rows":\##(rows.count),"columns":\##(columns),"styles":\##(styles),"row_spans":[\##(spans.joined(separator: ","))],"terminal_foreground":"#fff","terminal_background":"#000"\##(extra)}}"##.utf8)
	}

	static func text(_ line: TerminalLine) -> String { line.runs.map(\.text).joined() }

	@Test func decodesTheFixture() throws {
		let g = try #require(try TerminalGrid.decode(FakeTerminalBackend.fixture))
		#expect(g.rows == 18)
		#expect(g.columns == 64)
		#expect(g.styles.count == 7)
		#expect(g.spans.count == 19)
		#expect(g.foreground == TerminalColor(css: "#e6e6e6"))
		#expect(g.background == TerminalColor(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1C / 255))
		let bold = try #require(g.styles[1])
		#expect(bold.bold && !bold.italic)
		#expect(g.styles[5]?.italic == true && g.styles[5]?.underline == true)
		// The JSON surrogate pairs came through as U+10EEEE, six cells of them.
		let pic = try #require(g.spans.first { $0.row == 3 })
		#expect(pic.text.unicodeScalars.allSatisfy { $0 == TerminalLines.placeholder })
		#expect(pic.width == 6)
	}

	@Test func ignoresBookkeepingAndUnknownFields() throws {
		// render_revision changes on every read; it must not make two screens differ,
		// or the repaint guard never holds (src/serve.control.test.ts:184-196).
		let a = try TerminalGrid.decode(Self.screen([[(0, "hello", 0)]], extra: #","render_revision":7,"terminal_theme_revision":1204,"surface_id":"x""#))
		let b = try TerminalGrid.decode(Self.screen([[(0, "hello", 0)]], extra: #","render_revision":8"#))
		#expect(a != nil)
		#expect(a == b)
		let c = try TerminalGrid.decode(Self.screen([[(0, "goodbye", 0)]]))
		#expect(a != c)
	}

	@Test func lenientAboutShape() throws {
		#expect(try TerminalGrid.decode(Data(#"{"error":"x"}"#.utf8)) == nil)
		#expect(throws: (any Error).self) { try TerminalGrid.decode(Data("not json".utf8)) }
		// A span off the grid, and a style with only extra fields, are not fatal.
		let g = try #require(try TerminalGrid.decode(Data(#"{"render_grid":{"rows":1,"columns":10,"styles":[{"id":0,"foreground_source":"default"}],"row_spans":[{"row":5,"column":0,"style_id":0,"text":"lost"},{"row":0,"column":0,"style_id":9,"text":"kept"}]}}"#.utf8)))
		#expect(g.spans.map(\.text) == ["kept"])
		#expect(g.foreground == nil)
	}

	@Test func parsesColors() {
		#expect(TerminalColor(css: "#fff") == TerminalColor(red: 1, green: 1, blue: 1))
		#expect(TerminalColor(css: "#000000") == TerminalColor(red: 0, green: 0, blue: 0))
		#expect(TerminalColor(css: "rgb(255, 0, 0)") == TerminalColor(red: 1, green: 0, blue: 0))
		#expect(TerminalColor(css: "#ff000080")?.alpha == Double(0x80) / 255)
		#expect(TerminalColor(css: "red") == nil)
		#expect(TerminalColor(css: "#ggg") == nil)
	}

	@Test func inverseSwapsColorsAndTheDefaultBackgroundIsNotPainted() throws {
		let g = try #require(try TerminalGrid.decode(FakeTerminalBackend.fixture))
		// The cursor: inverse with no colors of its own draws terminal fg as its bg.
		let cursor = try #require(g.styles[3]).colors(in: g)
		#expect(cursor.foreground == g.background)
		#expect(cursor.background == g.foreground)
		let plain = TerminalStyle(foreground: nil, background: g.background).colors(in: g)
		#expect(plain.background == nil)
	}

	@Test func exactPlacesSpansByColumn() throws {
		let g = try #require(try TerminalGrid.decode(Self.screen([[(6, "world", 0), (0, "hello", 0)], []])))
		let lines = TerminalLines.build(g, wrapped: false)
		#expect(lines.count == 2)
		#expect(Self.text(lines[0]) == "hello world")
		#expect(lines[0].runs[1].styleID == nil, "the gap is default-styled padding")
		#expect(lines[1].isBlank)
	}

	@Test func widthCountsScalarsNotCharacters() {
		// "é" as e + combining acute is one Character but two cells to the terminal.
		#expect(TerminalSpan(row: 0, column: 0, styleID: 0, text: "e\u{301}x").width == 3)
	}

	@Test func pictureBecomesOneChipNamedFromAbove() throws {
		let g = try #require(try TerminalGrid.decode(FakeTerminalBackend.fixture))
		let pics = TerminalLines.pictures(g.spansByRow())
		#expect(pics == [TerminalLines.Picture(top: 3, bottom: 4, left: 4, right: 9, name: "preview.png")])
		let lines = TerminalLines.build(g, wrapped: false)
		#expect(lines.first { $0.id == 3 }?.kind == .picture(name: "preview.png"))
		#expect(!lines.contains { $0.id == 4 }, "the picture's other rows are the chip")
		#expect(lines.count == 17)
	}

	/// Claude Code's own thumbnails: framed, side by side, no file name, each in its own
	/// color. They were drawn as one label, "picture", between the frames' leftovers.
	@Test func thumbnailsSideBySideAreEachTheirOwnPicture() throws {
		let p = String(repeating: "\u{10EEEE}\u{305}", count: 4)
		let row: [(Int, String, Int)] = [(0, "  │ ", 0), (4, p, 1), (8, " │ │ ", 0), (13, p, 2), (17, " │", 0)]
		let json = Self.screen([
			[(0, "⏺ Compared it with other.png.", 0)],
			[(0, "  ╭──────╮ ╭──────╮", 0)], row, row, [(0, "  ╰──────╯ ╰──────╯", 0)],
			[(0, "after", 0)],
		])
		var g = try #require(try TerminalGrid.decode(json))
		g.styles[1] = TerminalStyle(foreground: TerminalColor(css: "#7F168C"), background: nil)
		g.styles[2] = TerminalStyle(foreground: TerminalColor(css: "#7F168D"), background: nil)
		for wrapped in [true, false] {
			let kinds = TerminalLines.build(g, wrapped: wrapped).map(\.kind)
			#expect(kinds.count == 3, "the frames go with the pictures")
			#expect(kinds[1] == .thumbs(["#7F168C", "#7F168D"]), "not named after a file the sentence above mentions")
		}
		#expect(TerminalLines.plainText(g).contains("[picture] [picture]"))
	}

	/// herdr and Windows draw no kitty pictures: a picture sent with a message is only its
	/// `[Image #N]` tag, on the message and on its echo. Drawn once, under the first, and
	/// never for one still in the input box, which the record does not have yet.
	/// A Windows session's repainted rows: the indent in the same run as the cells (B-48).
	/// Every row belongs to the one picture, and no cell is ever drawn as text.
	@Test(arguments: [true, false])
	func aPictureRowIndentedInItsOwnColorIsStillThePicture(_ wrapped: Bool) throws {
		let cells = "\u{10EEEE}\u{0357}\u{0305}\u{10EEEE}\u{0357}\u{030D}"
		let g = try #require(try TerminalGrid.decode(Self.screen([
			[(0, "uiprev/q.png", 0)], [(0, "     ", 0), (5, cells, 1)], [(0, "     " + cells, 1)], [(0, "     " + cells + "  ", 1)], [(0, "after", 0)],
		])))
		let lines = TerminalLines.build(g, wrapped: wrapped)
		#expect(lines.filter { $0.kind == .picture(name: "q.png") }.count == 1)
		#expect(!lines.contains { $0.runs.contains { $0.text.unicodeScalars.contains(TerminalLines.placeholder) } })
		#expect(lines.count == 3, "the name, the picture, what follows")
	}

	@Test func aSentPictureIsDrawnOnceUnderItsTag() throws {
		let rule = String(repeating: "─", count: 30)
		let g = try TerminalGrid.decode(Self.screen([
			[(0, "❯ [Image #10] [Image #11] which?", 0)],
			[(0, "  ⎿  [Image #10]", 0)],
			[(0, rule, 0)],
			[(0, "❯ [Image #12] draft", 0)],
			[(0, rule, 0)],
		]))
		let lines = TerminalLines.build(try #require(g), wrapped: true)
		let pictures = lines.compactMap { if case .picture(let n) = $0.kind { n } else { nil } }
		#expect(pictures == ["[Image #10]", "[Image #11]"])
		#expect(lines.firstIndex { $0.kind == .picture(name: "[Image #10]") } == 1, "right under its message")
		#expect(Set(lines.map(\.id)).count == lines.count, "ids stay unique")
		#expect(TerminalLines.pastedTags("[Image #0] [Image #x] [Image #3]") == ["[Image #3]"])
	}

	@Test func imageNamesAreFoundInText() {
		#expect(TerminalLines.imageNames("⎿  Read shots/a-b_c.PNG (12KB) and x.jpeg") == ["a-b_c.PNG", "x.jpeg"])
		#expect(TerminalLines.imageNames("no pictures here.") == [])
	}

	@Test func wrappedKeepsBoxesAndTheStatusBarWhole() throws {
		let g = try #require(try TerminalGrid.decode(FakeTerminalBackend.fixture))
		let lines = Dictionary(uniqueKeysWithValues: TerminalLines.build(g, wrapped: true).map { ($0.id, $0) })
		#expect(lines[7]?.kind == .fixed, "a box side is a drawing")
		#expect(lines[15]?.kind == .fixed, "below the last rule is the status bar")
		#expect(lines[0]?.kind == .text)
		#expect(lines[12]?.kind == .fixed, "the input box's rule is a drawing too")
		// Exact, nothing is fixed: the whole grid is already drawn as the terminal has it.
		#expect(!TerminalLines.build(g, wrapped: false).contains { $0.kind == .fixed })
	}

	@Test func wrappedCollapsesGapsAndAlignsRightHints() throws {
		let g = try #require(try TerminalGrid.decode(Self.screen([
			[(0, "model", 0), (30, "ctx 42%   ", 0)],
			[(22, "✔ Update installed", 0)],
			[(0, "==========", 0)],
		], columns: 40)))
		let lines = TerminalLines.build(g, wrapped: true)
		#expect(Self.text(lines[0]) == "model  ctx 42%", "a 25-cell gap reads as two spaces, trailing blanks go")
		#expect(!lines[0].rightAligned)
		#expect(lines[1].rightAligned)
		#expect(Self.text(lines[1]) == "✔ Update installed")
		#expect(lines[2].kind == .rule, "a divider is clipped, not wrapped")
	}

	@Test func wrappedFoldsBlankRunsAndExactKeepsThem() throws {
		// Claude Code's shape: a reply at the top, a screenful of nothing, the prompt.
		let rows: [[(Int, String, Int)]] = [[(0, "the reply", 0)]] + Array(repeating: [], count: 6)
			+ [[(0, "    ", 0)], [(0, "> ", 0)], [], []]
		let g = try #require(try TerminalGrid.decode(Self.screen(rows)))
		let wrapped = TerminalLines.build(g, wrapped: true)
		#expect(wrapped.map(Self.text) == ["the reply", "", ">", ""], "each blank run is one line, blank spans included")
		#expect(TerminalLines.build(g, wrapped: false).count == rows.count, "the true grid keeps every row")
	}

	@Test func aPictureIsNeverFoldedAsBlank() throws {
		let g = try #require(try TerminalGrid.decode(FakeTerminalBackend.fixture))
		#expect(TerminalLines.build(g, wrapped: true).contains { $0.kind == .picture(name: "preview.png") })
	}

	@Test func plainTextIsTheScreenTrimmed() throws {
		let g = try #require(try TerminalGrid.decode(Self.screen([
			[], [(0, "hello", 0), (8, "world   ", 0)], [], [], [(2, "x", 0)], [], [],
		])))
		#expect(TerminalLines.plainText(g) == "hello   world\n\n  x", "placed columns kept, trailing spaces and blank ends gone")
		let fixture = try #require(try TerminalGrid.decode(FakeTerminalBackend.fixture))
		let text = TerminalLines.plainText(fixture)
		#expect(text.contains("[picture preview.png]"))
		#expect(!text.unicodeScalars.contains(TerminalLines.placeholder), "placeholders would paste as garbage")
	}

	@Test func readableSizeFollowsDynamicType() {
		let normal = TerminalLayout.readableSize(.large)
		#expect(normal == UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize)
		#expect(TerminalLayout.readableSize(.extraExtraExtraLarge) > normal)
		#expect(TerminalLayout.readableSize(.accessibilityExtraExtraExtraLarge) == 24)
		// A size bigger than the true grid's fits wraps; the browser's 12 would not.
		#expect(TerminalLayout(columns: 30, width: 390, preferWrapped: true, readable: 22, advance: 0.6).wrapped)
	}

	@Test func keySymbolsExist() {
		for key in TerminalKey.allCases { if let s = key.symbol { #expect(UIImage(systemName: s) != nil, "\(s)") } }
	}

	@Test func footerIsBelowTheLastFullRule() {
		let rule = String(repeating: "─", count: 30)
		#expect(TerminalLines.footerStart(["a", rule, "b", "  \(rule)  ", "status"]) == 4)
		#expect(TerminalLines.footerStart(["a", "──── short"]) == 2)
		#expect(TerminalLines.drawn("│ x │"))
		#expect(!TerminalLines.drawn("└ Tip: one marker still wraps"))
		#expect(TerminalLines.isRule("========"))
		#expect(!TerminalLines.isRule("=======x"))
	}

	@Test(arguments: [
		// columns, width, preferWrapped -> wrapped, size, scrolls
		(64, 390.0, true, true, 12.0, false),
		(64, 390.0, false, false, 366.0 / (64 * 0.6), false),
		(193, 390.0, false, false, 8.0, true),
		(40, 390.0, true, false, 15.0, false),
	] as [(Int, Double, Bool, Bool, Double, Bool)])
	func layoutFollowsTheBrowsersPhoneRules(_ c: (Int, Double, Bool, Bool, Double, Bool)) {
		let l = TerminalLayout(columns: c.0, width: c.1, preferWrapped: c.2, advance: 0.6)
		#expect(l.wrapped == c.3)
		#expect(abs(Double(l.fontSize) - c.4) < 0.01)
		#expect(l.scrollsSideways == c.5)
	}

	@Test func narrowGridIsCenteredByInset() {
		let l = TerminalLayout(columns: 40, width: 390, preferWrapped: true, advance: 0.6)
		#expect(!l.cramped)
		#expect(abs(Double(l.inset) - (366 - 40 * 0.6 * 15) / 2) < 0.01)
	}
}
