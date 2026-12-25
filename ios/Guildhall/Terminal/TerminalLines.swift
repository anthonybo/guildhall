import Foundation

/// The grid turned into the lines the screen draws. Pure: no fonts, no views, so the
/// decisions are testable — a port of the row loop in `web/grid.ts` `paint()` and of
/// `web/picture.ts`.
///
/// Spans are PLACED, not concatenated: a gap between two spans is padded with spaces,
/// because a terminal row is a fixed number of cells and a missing one shifts
/// everything after it — that is what keeps a status bar or a gauge where the
/// terminal put it.
struct TerminalLine: Equatable, Identifiable, Sendable {
	enum Kind: Equatable, Sendable {
		/// Text. In wrapped mode it wraps at the screen's width.
		case text
		/// A row whose meaning is in its columns (a box, a meter, the status bar under
		/// the input box's rule): kept whole on one line and shrunk to fit, wrapped or
		/// not (`web/grid.ts:403-412`).
		case fixed
		/// A divider (one character repeated): clipped at the edge rather than wrapped
		/// into four lines of dashes (`web/grid.ts:432-438`).
		case rule
		/// A picture the terminal draws with kitty placeholders. Drawn as a chip naming
		/// it; the picture itself is a later phase.
		case picture(name: String?)
		/// Claude Code's own thumbnails that share these rows, by id (`#RRGGBB`), left to right.
		case thumbs([String])
	}

	/// The first terminal row this line comes from; a picture covers several.
	var id: Int
	var kind: Kind
	/// The runs to draw. `styleID` nil is a gap filled with default-styled spaces.
	var runs: [Run]
	/// Text the terminal pushed against its right edge ("✔ Update installed"): drawn
	/// right-aligned when wrapped, instead of as a run of spaces that forces a wrap.
	var rightAligned = false
	/// Cells this line really uses, to size a fixed row so it fits.
	var used: Int
	/// The runs styled, filled in by `TerminalRender` for drawing; nil from `build`.
	var attributed: AttributedString?
	/// The links on this line, for its own long-press menu; filled in with `attributed`.
	var links: [URL] = []

	struct Run: Equatable, Sendable {
		var text: String
		var styleID: Int?
	}

	var isBlank: Bool { runs.allSatisfy { $0.text.allSatisfy(\.isWhitespace) } }
}

enum TerminalLines {
	/// U+10EEEE: the kitty graphics protocol's placeholder; every cell an image
	/// covers holds one (`web/picture.ts:1-11`).
	static let placeholder: Unicode.Scalar = "\u{10EEEE}"

	/// Every line of `grid`, top to bottom. `wrapped` is the browser's reflow mode,
	/// used when the true grid would be too small to read (see `TerminalLayout`).
	static func build(_ grid: TerminalGrid, wrapped: Bool) -> [TerminalLine] {
		let byRow = grid.spansByRow()
		let texts = byRow.map { $0.map(\.text).joined() }
		let footer = footerStart(texts)
		let shown = pictures(byRow, styles: grid.styles)
		var out: [TerminalLine] = []
		var pasted = Set<String>()
		let inputTop = inputBoxTop(texts)
		var r = 0
		while r < grid.rows {
			let here = shown.filter { $0.top == r }
			if let pic = here.first, let end = here.map(\.bottom).max() {
				let ids = here.compactMap(\.thumb)
				if !ids.isEmpty { out.append(TerminalLine(id: r, kind: .thumbs(ids), runs: [], used: pic.right + 1)) }
				if ids.isEmpty || pic.name != nil {
					out.append(TerminalLine(id: ids.isEmpty ? r : -(r + 1) * 16, kind: .picture(name: pic.name), runs: [], used: pic.right + 1))
				}
				r = end + 1
				continue
			}
			// The frame round thumbnails goes with them: its sides are the pictures' own rows.
			if isFrame(texts[r]), shown.contains(where: { $0.top == r + 1 || $0.bottom == r - 1 }) {
				r += 1
				continue
			}
			out.append(line(r, byRow[r], text: texts[r], grid: grid, wrapped: wrapped, footer: footer))
			// A picture sent with a message shows only as `[Image #N]`, on the message and
			// again in its echo; it is drawn once, under the first. Rows from the input
			// box down are a message not sent yet, whose picture is not in the record.
			if r < inputTop {
				for tag in pastedTags(texts[r]) where pasted.insert(tag).inserted {
					// Its own id, below every row's: a row's id is its terminal row.
					out.append(TerminalLine(id: -(r + 1) * 16 - pasted.count, kind: .picture(name: tag), runs: [], used: 0))
				}
			}
			r += 1
		}
		return wrapped ? collapsingBlankRuns(out) : out
	}

	/// Runs of blank lines folded to one. Claude Code redraws its whole viewport and
	/// leaves most of it empty: on a phone the reply sat at the top, scrolled under the
	/// navigation bar, with a screenful of black between it and the prompt (seen in
	/// the first tour screenshot). Wrapped mode is for reading, so the empty rows go;
	/// the true grid keeps every row, because there a row is a position.
	static func collapsingBlankRuns(_ lines: [TerminalLine]) -> [TerminalLine] {
		var out: [TerminalLine] = []
		out.reserveCapacity(lines.count)
		var previousBlank = false
		for l in lines {
			let blank = l.isBlank && !isPicture(l)
			if blank && previousBlank { continue }
			out.append(l)
			previousBlank = blank
		}
		return out
	}

	/// A picture line has no runs, so `isBlank` is true of it; it is never blank.
	private static func isPicture(_ l: TerminalLine) -> Bool {
		switch l.kind {
		case .picture, .thumbs: true
		default: false
		}
	}

	/// The screen as plain text, for copying: every row as the TERMINAL placed it, also in
	/// Wrapped mode — a paragraph copies with a break at each terminal line, because
	/// rejoining lines would also join the ones the program meant to keep apart. Trailing
	/// spaces are dropped, runs of blank lines folded to one and blank lines at either end
	/// removed. A picture becomes `[picture name]`, not the private-use
	/// placeholder characters that draw it, which would paste as garbage.
	static func plainText(_ grid: TerminalGrid) -> String {
		var rows: [String] = []
		for l in build(grid, wrapped: false) {
			if case .picture(let name) = l.kind {
				rows.append(name.map { "[picture \($0)]" } ?? "[picture]")
			} else if case .thumbs(let ids) = l.kind {
				rows.append(ids.map { _ in "[picture]" }.joined(separator: " "))
			} else {
				rows.append(l.runs.map(\.text).joined().trimmingTrailingSpaces())
			}
		}
		var out: [String] = []
		for row in rows where !(row.isEmpty && (out.last?.isEmpty ?? true)) { out.append(row) }
		while out.last?.isEmpty == true { out.removeLast() }
		return out.joined(separator: "\n")
	}

	private static func line(_ r: Int, _ spans: [TerminalSpan], text: String, grid: TerminalGrid, wrapped: Bool, footer: Int) -> TerminalLine {
		let used = spans.map { $0.column + $0.text.trimmingTrailingSpaces().unicodeScalars.count }.max() ?? 0
		let fixed = wrapped && (r >= footer || drawn(text))
		guard wrapped, !fixed else {
			// Exact, or a fixed row: every cell where the terminal put it.
			var runs: [TerminalLine.Run] = []
			var col = 0
			for s in spans {
				if s.column > col { runs.append(.init(text: String(repeating: " ", count: s.column - col), styleID: nil)) }
				runs.append(.init(text: s.text, styleID: s.styleID))
				col = max(col, s.column + s.width)
			}
			return TerminalLine(id: r, kind: fixed ? .fixed : .text, runs: runs, used: used)
		}
		// Wrapped: the row is no longer a row, so column gaps place nothing; they
		// collapse to a readable separation (at most two spaces), and the spaces after
		// the last visible character are dropped — wrapped, they hang off the edge.
		// Counted from the first span's COLUMN as well as its leading spaces. The browser
		// counts only spaces in the joined text, but cmux leaves default-styled blanks out
		// (`web/reflow.ts:57-59`), so a hint placed at column 46 with no blank span
		// before it was never seen as pushed right there.
		let lead = spans.first.map { $0.column + $0.text.unicodeScalars.prefix { $0 == " " }.count } ?? 0
		let indent = text.allSatisfy(\.isWhitespace) ? 0 : lead
		let right = !text.allSatisfy(\.isWhitespace) && Double(indent) >= Double(grid.columns) / 3 && used >= grid.columns - 3
		let lastSeen = spans.lastIndex { !$0.text.allSatisfy(\.isWhitespace) } ?? -1
		var runs: [TerminalLine.Run] = []
		var col = 0
		var first = true
		var rule = false
		for (i, s) in spans.enumerated() where i <= lastSeen {
			if s.column > col, !(right && first) { runs.append(.init(text: String(repeating: " ", count: min(2, s.column - col)), styleID: nil)) }
			var t = right && first ? String(s.text.drop { $0 == " " }) : s.text
			if i == lastSeen { t = t.trimmingTrailingSpaces() }
			if !t.isEmpty { first = false }
			if isRule(s.text) { rule = true }
			runs.append(.init(text: t, styleID: s.styleID))
			col = s.column + s.width
		}
		return TerminalLine(id: r, kind: rule ? .rule : .text, runs: runs, rightAligned: right, used: used)
	}

	/// The first row of the status bar: everything below the last full-width rule
	/// (`web/grid.ts:367-375`), or the end of the grid when there is none.
	/// The rule over Claude Code's input box: the second-to-last full rule (the last is
	/// under it). Everything when there is not that pair.
	static func inputBoxTop(_ texts: [String]) -> Int {
		let rules = texts.indices.filter { isFullRule(texts[$0]) }
		return rules.count >= 2 ? rules[rules.count - 2] : texts.count
	}

	/// `[Image #N]` tags in a row, in order: how Claude Code shows a picture sent with a
	/// message. The tag is also the reference `/api/image?pasted=N` is fetched by.
	static func pastedTags(_ text: String) -> [String] {
		guard text.contains("[Image #") else { return [] }
		return text.matches(of: /\[Image #([1-9][0-9]{0,5})\]/).map { String($0.output.0) }
	}

	static func footerStart(_ texts: [String]) -> Int {
		for r in texts.indices.reversed() where isFullRule(texts[r]) { return r + 1 }
		return texts.count
	}

	/// `^\s*─{20,}\s*$`: the input box's top and bottom lines.
	static func isFullRule(_ text: String) -> Bool {
		let t = text.trimmingCharacters(in: .whitespaces)
		return t.unicodeScalars.count >= 20 && t.unicodeScalars.allSatisfy { $0 == "─" }
	}

	/// A row that is a drawing: two or more box-drawing or block characters
	/// (U+2500-U+259F). One alone is usually a tree marker in front of prose and
	/// should still wrap (`web/grid.ts:118-124`).
	static func drawn(_ text: String) -> Bool {
		var n = 0
		for u in text.unicodeScalars where (0x2500...0x259F).contains(u.value) {
			n += 1
			if n >= 2 { return true }
		}
		return false
	}

	/// `^(\S)\1{7,}$`: one non-space character repeated eight or more times.
	static func isRule(_ text: String) -> Bool {
		let u = Array(text.trimmingCharacters(in: .whitespaces).unicodeScalars)
		guard u.count >= 8, let c = u.first, !CharacterSet.whitespaces.contains(c) else { return false }
		return u.allSatisfy { $0 == c }
	}

	// MARK: Pictures — web/picture.ts

	struct Picture: Equatable {
		var top: Int
		var bottom: Int
		var left: Int
		var right: Int
		var name: String?
		/// `#RRGGBB`: its id, when it has no name.
		var thumb: String?
	}

	/// Placeholder cells of one color are one picture: Claude Code sets its thumbnails side
	/// by side, and taking a row of placeholders as one picture drew three screenshots as
	/// one label. Its name is the last image file named on the row above, or two above when
	/// a blank row sits between (`web/picture.ts`). One without a name — every thumbnail —
	/// goes by its id instead, the color of its cells.
	static func pictures(_ byRow: [[TerminalSpan]], styles: [Int: TerminalStyle] = [:]) -> [Picture] {
		var out: [Picture] = []
		var style: [Int] = []
		for (r, spans) in byRow.enumerated() {
			for s in spans where s.text.unicodeScalars.first == placeholder {
				let right = s.column + max(1, s.text.unicodeScalars.filter { $0 == placeholder }.count) - 1
				if let i = out.indices.last(where: { style[$0] == s.styleID && out[$0].bottom >= r - 1 }) {
					out[i].bottom = r
					out[i].left = min(out[i].left, s.column)
					out[i].right = max(out[i].right, right)
				} else {
					out.append(Picture(top: r, bottom: r, left: s.column, right: right))
					style.append(s.styleID)
				}
			}
		}
		for i in out.indices {
			let above = [out[i].top - 1, out[i].top - 2].filter { $0 >= 0 }.map { byRow[$0].map(\.text).joined() }
			// Not over a thumbnail's frame: what is above that is a sentence, which may
			// mention some other file.
			if let first = above.first, !isFrame(first) {
				out[i].name = above.lazy.compactMap { imageNames($0).last }.first
			}
			if out[i].name == nil, let c = styles[style[i]]?.foreground {
				out[i].thumb = "#" + [c.red, c.green, c.blue].map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
			}
		}
		return out.sorted { ($0.top, $0.left) < ($1.top, $1.left) }
	}

	/// The top or bottom of the frames around a row of thumbnails, and nothing else.
	static func isFrame(_ text: String) -> Bool {
		let t = text.trimmingCharacters(in: .whitespaces)
		guard let a = t.first, let b = t.last, t.count > 2, (a == "╭" && b == "╮") || (a == "╰" && b == "╯") else { return false }
		return t.allSatisfy { "╭╮╰╯─ ".contains($0) }
	}

	private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff", "bmp"]

	/// Image file names in a line, as Claude Code prints one under a Read
	/// (`/[\w@%+=,.-]+\.(?:png|jpe?g|gif|webp|heic|tiff?|bmp)\b/gi`), without a regex:
	/// split into runs of file-name characters, keep the ones ending in an image type.
	static func imageNames(_ text: String) -> [String] {
		var out: [String] = []
		var token = ""
		func flush() {
			if let dot = token.lastIndex(of: "."), dot > token.startIndex, imageExtensions.contains(token[token.index(after: dot)...].lowercased()) {
				out.append(token)
			}
			token = ""
		}
		for ch in text {
			if ch.isLetter || ch.isNumber || "_@%+=,.-".contains(ch) { token.append(ch) } else { flush() }
		}
		flush()
		return out
	}
}

extension String {
	func trimmingTrailingSpaces() -> String {
		var s = Substring(self)
		while s.last?.isWhitespace == true { s = s.dropLast() }
		return String(s)
	}
}
