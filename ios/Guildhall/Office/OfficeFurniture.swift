import Foundation

/// The furniture the phone's office adds to the browser's props (`props.ts`): windows, a
/// clock, desks, the break room's couch, water cooler, coffee and ping-pong table, the walls
/// between rooms. In the room's own palette, drawn here rather than taken from an asset
/// pack whose license could not be confirmed.
extension OfficeArt {
	enum Furniture {
		static let wood = rgb(146, 104, 66), woodDk = rgb(104, 72, 44), woodLt = rgb(176, 130, 86)
		static let plank = rgb(128, 92, 62), plankAlt = rgb(118, 84, 56), plankSeam = rgb(92, 64, 42)
		static let sky = rgb(118, 168, 222), skyHi = rgb(160, 200, 240), city = rgb(70, 100, 150), cityDk = rgb(52, 76, 120)
		static let frame = rgb(200, 196, 214)
		static let partition = rgb(132, 134, 156), partitionTop = rgb(170, 172, 194), partitionDk = rgb(96, 98, 120)
		static let chair = rgb(46, 48, 62), chairHi = rgb(70, 74, 94)
		static let couch = rgb(168, 76, 84), couchHi = rgb(196, 98, 104), couchDk = rgb(124, 52, 62)
		static let table = rgb(52, 128, 92), tableEdge = rgb(236, 238, 242), tableDk = rgb(36, 88, 64)
		static let steel = rgb(176, 184, 196), steelDk = rgb(120, 128, 142), black = rgb(28, 30, 40)
		static let paper = rgb(240, 240, 236), water = rgb(130, 190, 240), led = rgb(120, 230, 140)
		/// Your office's carpet: warm, so the room the phone is about reads as its own.
		static let carpet = rgb(110, 92, 60), carpetAlt = rgb(102, 85, 55)
	}
}

extension OfficeArt.Pixels {
	private typealias Ink = OfficeArt.Furniture

	/// `g` over what is there, its transparent pixels left alone.
	mutating func blit(_ g: CharacterSprite.Grid?, _ x: Int, _ y: Int) {
		guard let g else { return }
		for j in 0..<g.height {
			for i in 0..<g.width {
				if let c = g[i, j] { put(x + i, y + j, c) }
			}
		}
	}

	/// The room's 16-pixel checkerboard, aligned to the room rather than to `x, y`, so two
	/// patches of it meet without a seam.
	mutating func checker(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ a: OfficeArt.RGB, _ b: OfficeArt.RGB) {
		for j in 0..<h { for i in 0..<w { put(x + i, y + j, ((x + i) / 16 + (y + j) / 16) % 2 == 0 ? a : b) } }
	}

	/// Floorboards six pixels deep, their joints staggered row by row.
	mutating func planks(_ x: Int, _ y: Int, _ w: Int, _ h: Int) {
		for j in 0..<h {
			let row = (y + j) / 6
			for i in 0..<w {
				let seam = (y + j) % 6 == 5 || (x + i + row * 13) % 40 == 0
				put(x + i, y + j, seam ? Ink.plankSeam : (row % 2 == 0 ? Ink.plank : Ink.plankAlt))
			}
		}
	}

	/// The back wall, `w` wide: a lip, the stone, a skirting board.
	mutating func backWall(_ w: Int, _ h: Int) {
		box(0, 0, w, h, OfficeArt.wallStone)
		box(0, 0, w, 3, OfficeArt.wallLip)
		box(0, h - 3, w, 3, OfficeArt.floorDark)
	}

	mutating func window(_ x: Int, _ y: Int, _ w: Int, _ h: Int) {
		box(x, y, w, h, Ink.frame)
		box(x + 2, y + 2, w - 4, h - 4, Ink.sky)
		box(x + 2, y + 2, w - 4, 4, Ink.skyHi)
		// A skyline along the bottom of the glass.
		var bx = x + 2, k = 0
		while bx < x + w - 2 {
			let bw = [5, 4, 6, 3][k % 4], bh = [7, 11, 5, 9][k % 4]
			box(bx, y + h - 2 - bh, min(bw, x + w - 2 - bx), bh, k % 2 == 0 ? Ink.city : Ink.cityDk)
			bx += bw + 1
			k += 1
		}
		box(x + w / 2 - 1, y + 2, 2, h - 4, Ink.frame)
		box(x, y + h, w, 2, Ink.steelDk)
	}

	mutating func clock(_ x: Int, _ y: Int) {
		box(x + 2, y, 6, 10, Ink.frame)
		box(x, y + 2, 10, 6, Ink.frame)
		box(x + 1, y + 1, 8, 8, Ink.frame)
		box(x + 2, y + 2, 6, 6, Ink.paper)
		box(x + 5, y + 3, 1, 3, Ink.black)
		box(x + 5, y + 5, 2, 1, Ink.black)
	}

	/// A desk 32 wide with its legs and the chair in front; `y` is where the monitor's top
	/// goes. What stands on it is the caller's.
	mutating func desk(_ x: Int, _ y: Int, w: Int = 32, chair: Bool = true) {
		box(x, y + 14, w, 10, Ink.wood)
		box(x, y + 14, w, 1, Ink.woodLt)
		box(x, y + 24, w, 2, Ink.woodDk)
		box(x + 1, y + 26, 2, 4, Ink.woodDk)
		box(x + w - 3, y + 26, 2, 4, Ink.woodDk)
		guard chair else { return }
		box(x + w / 2 - 6, y + 30, 12, 6, Ink.chair)
		box(x + w / 2 - 6, y + 30, 12, 1, Ink.chairHi)
		box(x + w / 2 - 1, y + 36, 2, 3, Ink.chairHi)
	}

	/// A two-seat couch `w` wide, back at `y`.
	mutating func couch(_ x: Int, _ y: Int, _ w: Int) {
		box(x, y, w, 8, Ink.couchDk)
		box(x + 1, y + 1, w - 2, 6, Ink.couch)
		box(x, y + 8, w, 8, Ink.couch)
		box(x + 2, y + 9, w - 4, 1, Ink.couchHi)
		box(x - 3, y + 4, 4, 12, Ink.couchDk)
		box(x + w - 1, y + 4, 4, 12, Ink.couchDk)
		box(x, y + 16, w, 2, Ink.couchDk)
	}

	/// The coffee machine on its counter, 16 wide.
	mutating func coffee(_ x: Int, _ y: Int) {
		box(x, y + 12, 16, 14, Ink.woodDk)
		box(x, y + 12, 16, 2, Ink.wood)
		box(x + 3, y, 10, 13, Ink.black)
		box(x + 4, y + 1, 8, 3, Ink.steelDk)
		box(x + 6, y + 6, 4, 3, Ink.steel)
		box(x + 7, y + 10, 3, 3, Ink.paper)
		put(x + 11, y + 2, Ink.led)
	}

	/// The water cooler, 12 wide.
	mutating func cooler(_ x: Int, _ y: Int) {
		box(x + 2, y, 8, 9, Ink.water)
		box(x + 3, y + 1, 2, 6, Ink.skyHi)
		box(x, y + 9, 12, 17, rgbPaper)
		box(x, y + 9, 12, 2, Ink.steel)
		box(x + 4, y + 13, 4, 2, Ink.steelDk)
	}

	private var rgbPaper: OfficeArt.RGB { OfficeArt.rgb(226, 228, 236) }

	/// A ping-pong table seen from above and in front: green top, white edges and center
	/// line, the net across the middle, legs underneath.
	mutating func pingPong(_ x: Int, _ y: Int, _ w: Int, _ h: Int) {
		box(x, y, w, h, Ink.tableEdge)
		box(x + 1, y + 1, w - 2, h - 2, Ink.table)
		box(x + 1, y + h / 2, w - 2, 1, Ink.tableEdge)
		box(x + w / 2 - 1, y - 2, 2, h + 2, Ink.paper)
		box(x + w / 2 - 1, y - 2, 2, 1, Ink.steelDk)
		box(x, y + h, w, 2, Ink.tableDk)
		box(x + 2, y + h + 2, 2, 4, Ink.tableDk)
		box(x + w - 4, y + h + 2, 2, 4, Ink.tableDk)
	}

	/// A low wall across the room at `y`, 10 deep, with a doorway `doorW` wide at `doorX`.
	mutating func divider(_ y: Int, width: Int, doorX: Int, doorW: Int) {
		for (x, w) in [(0, doorX), (doorX + doorW, width - doorX - doorW)] where w > 0 {
			box(x, y, w, 8, Ink.partition)
			box(x, y, w, 2, Ink.partitionTop)
			box(x, y + 8, w, 2, Ink.partitionDk)
		}
	}
}
