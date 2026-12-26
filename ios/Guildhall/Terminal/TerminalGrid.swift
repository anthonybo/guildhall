import Foundation

/// One `/api/screen` reply, decoded: cmux's `terminal.replay` `render_grid`
/// (ios/API.md §3, `web/cell.ts:8-10`).
///
/// Equatable on purpose, and with cmux's bookkeeping counters left out: two reads of
/// an untouched terminal differ only in `render_revision` and
/// `terminal_theme_revision` (`src/serve.control.test.ts:184-196`), so comparing
/// these is "has anything drawn changed" — the browser's repaint guard
/// (`web/termpoll.ts:93-102`), which is what keeps a long-press selection alive.
struct TerminalGrid: Equatable, Sendable {
	var rows: Int
	var columns: Int
	var styles: [Int: TerminalStyle]
	var spans: [TerminalSpan]
	var foreground: TerminalColor?
	var background: TerminalColor?

	/// The grid in a `/api/screen` body, or nil when the body has no `render_grid`
	/// (the browser draws nothing then, `web/termpoll.ts:92`). Throws only when the
	/// body is not JSON of that shape at all.
	///
	/// Lenient, as API.md asks: unknown fields are ignored, every style flag is
	/// optional, and a span outside the grid is dropped rather than failing the screen.
	static func decode(_ data: Data) throws -> TerminalGrid? {
		let reply = try JSONDecoder().decode(Reply.self, from: data)
		guard let g = reply.render_grid else { return nil }
		let rows = max(0, min(g.rows ?? 0, 1000))
		var styles: [Int: TerminalStyle] = [:]
		for s in g.styles ?? [] { styles[s.id] = TerminalStyle(s) }
		let spans = (g.row_spans ?? []).flatMap { s -> [TerminalSpan] in
			guard s.row >= 0, s.row < rows, !s.text.isEmpty else { return [] }
			return TerminalSpan(row: s.row, column: max(0, s.column), styleID: s.style_id ?? 0, text: s.text).cellsApart()
		}
		return TerminalGrid(
			rows: rows,
			columns: max(1, g.columns ?? 1),
			styles: styles,
			spans: spans,
			foreground: g.terminal_foreground.flatMap(TerminalColor.init(css:)),
			background: g.terminal_background.flatMap(TerminalColor.init(css:))
		)
	}

	/// The spans of each row, ordered by column. Spans arrive in no guaranteed order
	/// (API.md §3).
	func spansByRow() -> [[TerminalSpan]] {
		var out = Array(repeating: [TerminalSpan](), count: rows)
		for s in spans { out[s.row].append(s) }
		for r in out.indices where out[r].count > 1 { out[r].sort { $0.column < $1.column } }
		return out
	}

	// The wire shape. Optional everywhere it can be, so a field cmux drops tomorrow
	// costs that field and not the screen.
	private struct Reply: Decodable {
		let render_grid: Wire?
	}
	private struct Wire: Decodable {
		let rows: Int?
		let columns: Int?
		let styles: [WireStyle]?
		let row_spans: [WireSpan]?
		let terminal_foreground: String?
		let terminal_background: String?
	}
	fileprivate struct WireStyle: Decodable {
		let id: Int
		let foreground: String?
		let background: String?
		let bold: Bool?
		let faint: Bool?
		let italic: Bool?
		let underline: Bool?
		let strikethrough: Bool?
		let inverse: Bool?
		let invisible: Bool?
	}
	private struct WireSpan: Decodable {
		let row: Int
		let column: Int
		let style_id: Int?
		let text: String
	}
}

struct TerminalStyle: Equatable, Sendable {
	var foreground: TerminalColor?
	var background: TerminalColor?
	var bold = false
	var faint = false
	var italic = false
	var underline = false
	var strikethrough = false
	var inverse = false
	var invisible = false

	fileprivate init(_ w: TerminalGrid.WireStyle) {
		foreground = w.foreground.flatMap(TerminalColor.init(css:))
		background = w.background.flatMap(TerminalColor.init(css:))
		bold = w.bold ?? false
		faint = w.faint ?? false
		italic = w.italic ?? false
		underline = w.underline ?? false
		strikethrough = w.strikethrough ?? false
		inverse = w.inverse ?? false
		invisible = w.invisible ?? false
	}

	init(foreground: TerminalColor? = nil, background: TerminalColor? = nil, inverse: Bool = false) {
		self.foreground = foreground
		self.background = background
		self.inverse = inverse
	}

	/// The colors this style is drawn in, after `inverse`, which is how cmux draws the
	/// cursor and a selected list row — there is no cursor field (API.md §3). nil means
	/// the terminal default. A background equal to the terminal's own is not painted
	/// (`web/cell.ts:45-48`), so it comes back nil too.
	func colors(in grid: TerminalGrid) -> (foreground: TerminalColor?, background: TerminalColor?) {
		let fg = inverse ? (background ?? grid.background) : foreground
		var bg = inverse ? (foreground ?? grid.foreground) : background
		if bg == grid.background { bg = nil }
		return (fg, bg)
	}
}

struct TerminalSpan: Equatable, Sendable {
	var row: Int
	var column: Int
	var styleID: Int
	var text: String

	/// Cells this span covers: one per Unicode scalar, as the browser counts
	/// (`[...text].length`). NOT `text.count`, which counts grapheme clusters — a
	/// kitty image placeholder carries combining marks that would fold whole runs of
	/// cells into one character.
	var width: Int { text.unicodeScalars.count }

	/// Picture cells split from text sharing their span. A picture is known by a span that
	/// starts with one, and a computer whose guildhall is older than B-48's fix sends a
	/// repainted row's indent and its cells together: drawn as text, a row of boxed "?".
	func cellsApart() -> [TerminalSpan] {
		let cell = TerminalLines.placeholder
		guard text.unicodeScalars.contains(cell) else { return [self] }
		var out: [TerminalSpan] = []
		var part = String.UnicodeScalarView()
		var inCells = false
		var start = column, at = column
		func close() {
			if !part.isEmpty { out.append(TerminalSpan(row: row, column: start, styleID: styleID, text: String(part))) }
			part = String.UnicodeScalarView()
			start = at
		}
		for u in text.unicodeScalars {
			// The marks after a cell say where in the image it is, and take no cell.
			let mark = inCells && u.properties.generalCategory == .nonspacingMark
			if !mark, (u == cell) != inCells {
				close()
				inCells = u == cell
			}
			part.append(u)
			if !mark { at += 1 }
		}
		close()
		return out
	}
}

/// A color as cmux sends it: a CSS string, `#rrggbb` in practice
/// (`src/reflow.test.ts` uses that form; the server test uses `#fff`).
struct TerminalColor: Equatable, Hashable, Sendable {
	var red: Double
	var green: Double
	var blue: Double
	var alpha: Double = 1

	/// `#rgb`, `#rrggbb`, `#rrggbbaa`, or `rgb(r, g, b)` / `rgba(r, g, b, a)`.
	/// Anything else is nil and draws in the terminal default rather than guessing.
	init?(css: String) {
		let s = css.trimmingCharacters(in: .whitespaces).lowercased()
		if s.hasPrefix("#") {
			let hex = Array(s.dropFirst())
			func byte(_ a: Character, _ b: Character) -> Double? { UInt8(String([a, b]), radix: 16).map { Double($0) / 255 } }
			switch hex.count {
			case 3:
				guard let r = byte(hex[0], hex[0]), let g = byte(hex[1], hex[1]), let b = byte(hex[2], hex[2]) else { return nil }
				self.init(red: r, green: g, blue: b)
			case 6, 8:
				guard let r = byte(hex[0], hex[1]), let g = byte(hex[2], hex[3]), let b = byte(hex[4], hex[5]) else { return nil }
				let a = hex.count == 8 ? byte(hex[6], hex[7]) : 1
				guard let a else { return nil }
				self.init(red: r, green: g, blue: b, alpha: a)
			default:
				return nil
			}
			return
		}
		guard s.hasPrefix("rgb"), let open = s.firstIndex(of: "("), let close = s.lastIndex(of: ")"), open < close else { return nil }
		let parts = s[s.index(after: open)..<close].split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
		guard parts.count == 3 || parts.count == 4, parts.allSatisfy({ $0 != nil }) else { return nil }
		self.init(red: parts[0]! / 255, green: parts[1]! / 255, blue: parts[2]! / 255, alpha: parts.count == 4 ? parts[3]! : 1)
	}

	init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
		self.red = red
		self.green = green
		self.blue = blue
		self.alpha = alpha
	}
}
