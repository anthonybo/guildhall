import CoreGraphics
import Foundation

/// The office's furniture, ported from the procedural drawing in `src/` so a desk on the
/// phone is the desk in the browser: the monitor and the level badge from `screens.ts`,
/// the wall decorations from `props.ts`, the colors from `theme.ts`.
///
/// Pure functions over `CharacterSprite.Grid`, the type the workers already use, so the
/// tests can hold each piece to the TypeScript's own pixels (`OfficeArtTests`). Nothing
/// here is a bitmap: every piece is drawn from the same boxes and the same colors.
enum OfficeArt {
	typealias RGB = CharacterSprite.RGB
	typealias Grid = CharacterSprite.Grid

	static func rgb(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> RGB { RGB(r: r, g: g, b: b) }

	// MARK: Colors (`C` and friends in src/theme.ts)

	static let floor = rgb(72, 68, 88)
	static let floorAlt = rgb(66, 62, 82)
	static let floorDark = rgb(40, 38, 52)
	static let wallStone = rgb(96, 92, 118)
	static let wallLip = rgb(128, 122, 152)
	static let deskEdge = rgb(104, 70, 44)
	static let deskCase = rgb(46, 48, 62)
	static let label = rgb(208, 208, 208)
	static let gold = rgb(255, 214, 92)
	static let night = rgb(26, 28, 40)
	static let ink = rgb(32, 34, 46)

	/// `LOOK.needs.color` and `LOOK.error.color`: the browser's orange and red marks.
	static let needsColor = rgb(255, 176, 60)
	static let errorColor = rgb(255, 95, 95)

	/// `ROOFS`: a carpet and nameplate color per project.
	static let roofs: [RGB] = [
		rgb(228, 96, 92), rgb(240, 148, 64), rgb(236, 200, 84), rgb(176, 208, 88),
		rgb(112, 200, 112), rgb(96, 206, 176), rgb(96, 190, 228), rgb(110, 150, 238),
		rgb(152, 130, 236), rgb(200, 124, 224), rgb(236, 120, 176), rgb(196, 152, 116),
	]

	/// `projectColours`: by index over the sorted names, so the same set of projects gets
	/// the same colors as the browser's room. Sorted by UTF-16 code units, which is what
	/// JavaScript's default sort compares.
	static func projectColors(_ names: some Sequence<String>) -> [String: RGB] {
		let sorted = Set(names).sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }
		var out: [String: RGB] = [:]
		for (i, name) in sorted.enumerated() { out[name] = roofs[i % roofs.count] }
		return out
	}

	// MARK: Drawing

	/// A blank grid with `box` and `put` that clip at the edges, as the TypeScript's do.
	struct Pixels {
		var grid: Grid

		init(_ w: Int, _ h: Int) {
			grid = Grid(width: w, height: h, pixels: Array(repeating: nil, count: w * h))
		}

		mutating func put(_ x: Int, _ y: Int, _ c: RGB) {
			guard x >= 0, y >= 0, x < grid.width, y < grid.height else { return }
			grid[x, y] = c
		}

		mutating func box(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ c: RGB) {
			guard w > 0, h > 0 else { return }
			for j in 0..<h { for i in 0..<w { put(x + i, y + j, c) } }
		}
	}

	/// `Kind` in screens.ts: the tool class a lit screen is tinted by.
	enum Kind: String, CaseIterable, Sendable {
		case edit, read, run, search, agent, think

		/// The session's `toolKind`, or `think` for none or one this app does not know.
		init(_ toolKind: String?) { self = toolKind.flatMap(Kind.init(rawValue:)) ?? .think }

		var tint: RGB {
			switch self {
			case .edit: rgb(120, 170, 255)
			case .read: rgb(110, 220, 235)
			case .run: rgb(250, 180, 90)
			case .search: rgb(200, 160, 250)
			case .agent: rgb(160, 235, 150)
			case .think: rgb(150, 160, 190)
			}
		}
	}

	/// `monitor()` in screens.ts, line for line: a 16x24 workstation, the screen on top and
	/// the desk surface (keyboard, the harness's mug, a stack of paper) below. A Codex
	/// session gets a laptop instead of a monitor, which is how the browser tells them apart.
	static func monitor(lit: Bool, frame: Int, seed: Int, kind: Kind, agent: String?) -> Grid {
		let caseColor = rgb(46, 48, 62), caseLit = rgb(72, 76, 96), base = rgb(38, 40, 52), dark = rgb(22, 24, 32)
		let code = [rgb(126, 220, 190), rgb(150, 190, 255), rgb(240, 200, 120), rgb(230, 140, 170), rgb(170, 210, 140)]
		var p = Pixels(16, 24)
		p.box(0, 16, 16, 8, rgb(138, 96, 62))
		p.box(0, 16, 16, 1, rgb(168, 122, 82))
		p.box(0, 23, 16, 1, rgb(104, 70, 44))
		let laptop = agent == "codex"
		if !laptop {
			p.box(7, 12, 2, 3, base)
			p.box(5, 15, 6, 1, caseColor)
		} else {
			p.box(0, 13, 16, 3, lit ? caseLit : caseColor)
			p.box(1, 13, 14, 1, rgb(92, 98, 118))
			p.box(0, 15, 16, 1, base)
		}
		p.box(3, 18, 9, 3, rgb(58, 62, 78))
		p.box(4, 19, 7, 1, rgb(92, 98, 118))
		// The harness colors from src/screens.ts HARNESS, so the phone and the room agree.
		let mug = agent == "codex" ? rgb(110, 186, 196) : agent == "qwen" ? rgb(140, 132, 250) : rgb(226, 118, 96)
		p.box(13, 18, 3, 3, mug)
		p.put(12, 19, mug)
		p.box(0, 19, 3, 2, rgb(236, 234, 226))
		let top = laptop ? 4 : 1, tall = laptop ? 9 : 11, x0 = laptop ? 2 : 1, wide = laptop ? 12 : 14
		p.box(x0, top, wide, tall, lit ? caseLit : caseColor)
		p.box(x0 + 1, top + 1, wide - 2, tall - 2, dark)
		let sy = top - 1
		if lit {
			let lens = [9, 6, 11, 7]
			for i in 0..<4 {
				let y = sy + 3 + i * 2
				let wob = ((frame + i * 3 + seed) % 5) - 2
				let len = max(2, min(11, lens[i] + wob))
				let indent = i == 1 || i == 3 ? 3 : 2
				var x = 0
				while x < len && indent + x < 13 {
					p.put(indent + x, y, i == 0 ? kind.tint : code[(i + seed) % code.count])
					x += 1
				}
			}
			if frame % 2 == 0 { p.put(3, sy + 9, rgb(250, 250, 250)) }
		} else {
			for x in 3..<11 { p.put(x, sy + 3, rgb(40, 44, 58)) }
		}
		return p.grid
	}

	/// The 3x5 digits of screens.ts.
	private static let digits: [Character: [String]] = [
		"0": ["111", "101", "101", "101", "111"], "1": ["010", "110", "010", "010", "111"],
		"2": ["111", "001", "111", "100", "111"], "3": ["111", "001", "111", "001", "111"],
		"4": ["101", "101", "111", "001", "001"], "5": ["111", "100", "111", "001", "111"],
		"6": ["111", "100", "111", "101", "111"], "7": ["111", "001", "010", "010", "010"],
		"8": ["111", "101", "111", "101", "111"], "9": ["111", "101", "111", "001", "111"],
	]

	/// `badge()` in screens.ts: the level on a little hanging card, its strip in the level
	/// tier's color — the same color pinned to the worker's shirt.
	static func badge(level: Int) -> Grid {
		let tier = CharacterSprite.tierColor(level: level)
		var p = Pixels(16, 16)
		let edge = rgb(90, 92, 102), card = rgb(238, 236, 228), inkColor = rgb(40, 42, 54)
		p.box(7, 0, 2, 2, edge)
		p.box(2, 2, 12, 13, edge)
		p.box(3, 3, 10, 3, tier)
		p.box(3, 6, 10, 8, card)
		let text = Array(String(max(1, min(99, level))))
		let startX = text.count > 1 ? 4 : 6
		for (i, ch) in text.enumerated() {
			for (y, row) in (digits[ch] ?? digits["0"]!).enumerated() {
				for (x, bit) in row.enumerated() where bit == "1" { p.put(startX + i * 4 + x, 8 + y, inkColor) }
			}
		}
		return p.grid
	}

	/// The raised hand: a "!" in a speech bubble over a worker who needs you, in the
	/// browser's own needs or error color with its dark glyph (the room's `▲` badge draws
	/// `C.night` on `LOOK.color`). New art, not ported: the browser marks this with a text
	/// cell beside the worker, and a phone has no text grid to put one in. 12x12.
	static func bubble(_ color: RGB) -> Grid {
		var p = Pixels(12, 12)
		// Rounded by cutting the corners, with a dark outline so it holds on any carpet.
		p.box(1, 0, 10, 10, night)
		p.box(0, 1, 12, 8, night)
		p.box(1, 1, 10, 8, color)
		// The tail, pointing down at the worker's head.
		p.box(4, 9, 4, 2, night)
		p.box(5, 9, 2, 1, color)
		p.put(5, 11, night)
		p.put(6, 11, night)
		// The "!", two pixels wide.
		p.box(5, 2, 2, 4, night)
		p.box(5, 7, 2, 1, night)
		return p.grid
	}

	/// Unread: a sticky note on the corner of the screen, in the browser's gold. New art;
	/// the browser marks unread on the list, not in the room. 6x6.
	static func note() -> Grid {
		var p = Pixels(6, 6)
		p.box(0, 0, 6, 6, night)
		p.box(1, 1, 4, 4, gold)
		p.box(1, 1, 4, 1, rgb(255, 236, 160))
		return p.grid
	}

	// MARK: Wall decorations (props.ts)

	private static let wood = rgb(146, 104, 66), woodDk = rgb(104, 72, 44)
	private static let steel = rgb(176, 184, 196), steelDk = rgb(120, 128, 142)

	/// `whiteboard()`: 32x16, hangs on the wall row.
	static func whiteboard() -> Grid {
		var p = Pixels(32, 16)
		let marker = rgb(110, 170, 220)
		p.box(1, 2, 30, 11, rgb(236, 238, 242))
		p.box(1, 2, 30, 1, steel)
		p.box(1, 12, 30, 1, steelDk)
		p.box(4, 5, 12, 1, marker)
		p.box(4, 7, 18, 1, marker)
		p.box(4, 9, 8, 1, rgb(230, 140, 130))
		p.box(20, 9, 6, 1, marker)
		return p.grid
	}

	/// `shelf()`: a 16x16 bookshelf.
	static func shelf() -> Grid {
		var p = Pixels(16, 16)
		let book = rgb(190, 90, 80), book2 = rgb(88, 132, 190), book3 = rgb(214, 176, 90)
		p.box(1, 1, 14, 14, woodDk)
		p.box(2, 2, 12, 5, wood)
		p.box(2, 8, 12, 6, wood)
		for (i, c) in [book, book2, book3, book2].enumerated() { p.box(3 + i * 3, 2, 2, 5, c) }
		for (i, c) in [book3, book, book2, book].enumerated() { p.box(3 + i * 3, 8, 2, 6, c) }
		return p.grid
	}

	/// `plant()`: a 16x16 potted plant.
	static func plant() -> Grid {
		var p = Pixels(16, 16)
		let leaf = rgb(78, 156, 92), leafDk = rgb(52, 118, 70), pot = rgb(166, 106, 78), potDk = rgb(124, 76, 56)
		p.box(5, 10, 6, 5, pot)
		p.box(5, 10, 6, 1, potDk)
		p.box(6, 14, 4, 1, potDk)
		p.box(6, 4, 4, 6, leafDk)
		p.box(4, 2, 3, 5, leaf)
		p.box(9, 1, 3, 6, leaf)
		p.box(7, 0, 2, 4, leafDk)
		p.put(3, 5, leaf)
		p.put(12, 4, leaf)
		return p.grid
	}

	/// The two-row floor tile: `floor` and `floorAlt` alternate tile by tile, as the
	/// room's checkerboard does. 32x32, so it repeats seamlessly.
	static func floorTile() -> Grid {
		var p = Pixels(32, 32)
		for ty in 0..<2 { for tx in 0..<2 { p.box(tx * 16, ty * 16, 16, 16, (tx + ty) % 2 == 1 ? floor : floorAlt) } }
		return p.grid
	}

	/// WCAG contrast between two colors, for the nameplates' test.
	static func contrast(_ a: RGB, _ b: RGB) -> Double {
		func lum(_ c: RGB) -> Double {
			func ch(_ v: UInt8) -> Double {
				let s = Double(v) / 255
				return s <= 0.039_28 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
			}
			return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b)
		}
		let (x, y) = (lum(a), lum(b))
		return (max(x, y) + 0.05) / (min(x, y) + 0.05)
	}
}
