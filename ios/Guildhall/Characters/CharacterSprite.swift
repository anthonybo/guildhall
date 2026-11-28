import CoreGraphics
import Foundation
import ImageIO

/// The office's worker sprites, cut and colored exactly as `src/characters.ts` does it,
/// so the person at a desk in the browser is the same person on the phone.
///
/// The sheets are `char_0..5.png` from pixel-agents (MIT, LICENSE-pixel-agents.txt in
/// the bundle). Each is 112x96: three direction rows (down, up, right) of seven 16x32
/// frames, left being right mirrored. Frames 0-2 walk, 3-4 type, 5-6 read.
///
/// Pure functions over plain pixels, so the tests can hold them to the TypeScript's own
/// output; drawing and caching live in `CharacterView.swift`.
enum CharacterSprite {
	static let frameWidth = 16
	static let frameHeight = 32
	/// The shipped sheet count, and what `palette` is taken modulo (`paletteCount()`).
	static let sheetCount = 6

	enum Facing: String, Sendable { case down, up, right, left }

	enum Pose: String, Sendable {
		case walk, typing, reading

		/// `POSE_FRAMES`: three drawn walk frames make a four-step cycle.
		var cycle: [Int] {
			switch self {
			case .walk: [0, 1, 2, 1]
			case .typing: [3, 4]
			case .reading: [5, 6]
			}
		}
	}

	struct RGB: Hashable, Sendable {
		var r: UInt8, g: UInt8, b: UInt8
	}

	/// A decoded sheet: straight (not premultiplied) RGBA, row-major.
	struct Sheet: Sendable {
		let width: Int
		let height: Int
		let rgba: [UInt8]
	}

	/// One frame: nil where the sheet is transparent.
	struct Grid: Equatable, Sendable {
		let width: Int
		let height: Int
		var pixels: [RGB?]

		subscript(x: Int, y: Int) -> RGB? {
			get { pixels[y * width + x] }
			set { pixels[y * width + x] = newValue }
		}
	}

	/// Decodes a PNG into straight RGBA, untouched by color management: the sheets carry
	/// no profile and the TypeScript reads the raw bytes, so any conversion here would
	/// shift every hue away from the browser's.
	static func decode(_ data: Data) -> Sheet? {
		guard let source = CGImageSourceCreateWithData(data as CFData, nil),
		      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
		      let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
		let w = image.width, h = image.height
		var bytes = [UInt8](repeating: 0, count: w * h * 4)
		let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
			guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
			                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
			ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
			return true
		}
		guard drawn else { return nil }
		// The sheets' alpha is only ever 0 or 255 (measured), so premultiplying loses
		// nothing; unpremultiply anyway so a future sheet with soft edges still matches.
		for i in stride(from: 0, to: bytes.count, by: 4) {
			let a = Int(bytes[i + 3])
			guard a > 0, a < 255 else { continue }
			for c in 0..<3 { bytes[i + c] = UInt8(min(255, (Int(bytes[i + c]) * 255 + a / 2) / a)) }
		}
		return Sheet(width: w, height: h, rgba: bytes)
	}

	/// `extract`: one frame, transparent where alpha is below half, mirrored for left.
	static func extract(_ sheet: Sheet, row: Int, frame: Int, flip: Bool) -> Grid {
		let x0 = frame * frameWidth, y0 = row * frameHeight
		var grid = Grid(width: frameWidth, height: frameHeight, pixels: [])
		grid.pixels.reserveCapacity(frameWidth * frameHeight)
		for y in 0..<frameHeight {
			for x in 0..<frameWidth {
				let sx = flip ? x0 + (frameWidth - 1 - x) : x0 + x
				let i = ((y0 + y) * sheet.width + sx) * 4
				guard i + 3 < sheet.rgba.count, sheet.rgba[i + 3] >= 128 else {
					grid.pixels.append(nil)
					continue
				}
				grid.pixels.append(RGB(r: sheet.rgba[i], g: sheet.rgba[i + 1], b: sheet.rgba[i + 2]))
			}
		}
		return grid
	}

	/// `hueRotate`: the same luma-preserving matrix and the same rounding, so two sessions
	/// sharing a sheet are told apart by the same colors the office gives them.
	static func hueRotate(_ g: Grid, degrees: Double) -> Grid {
		guard degrees != 0 else { return g }
		let a = degrees * .pi / 180
		let c = cos(a), s = sin(a)
		let m = [
			0.213 + c * 0.787 - s * 0.213,
			0.715 - c * 0.715 - s * 0.715,
			0.072 - c * 0.072 + s * 0.928,
			0.213 - c * 0.213 + s * 0.143,
			0.715 + c * 0.285 + s * 0.14,
			0.072 - c * 0.072 - s * 0.283,
			0.213 - c * 0.213 - s * 0.787,
			0.715 - c * 0.715 + s * 0.715,
			0.072 + c * 0.928 + s * 0.072,
		]
		// Math.round rounds halves up; for the non-negative values left after the clamp,
		// that is the same as rounding halves away from zero.
		func clamp(_ v: Double) -> UInt8 { v < 0 ? 0 : v > 255 ? 255 : UInt8(v.rounded(.toNearestOrAwayFromZero)) }
		var out = g
		out.pixels = g.pixels.map { p in
			guard let p else { return nil }
			let r = Double(p.r), gg = Double(p.g), b = Double(p.b)
			return RGB(r: clamp(r * m[0] + gg * m[1] + b * m[2]),
			           g: clamp(r * m[3] + gg * m[4] + b * m[5]),
			           b: clamp(r * m[6] + gg * m[7] + b * m[8]))
		}
		return out
	}

	/// `pinBadge`: the level tier's color pinned to the shirt like a name tag, three by
	/// three with a dark top and left edge, on the first torso row wide enough for it.
	static func pinBadge(_ g: Grid, color: RGB) -> Grid {
		var out = g
		let top = Int((Double(g.height) * 0.58).rounded(.toNearestOrAwayFromZero))
		let edge = RGB(r: 24, g: 26, b: 34)
		for y in top..<min(g.height, top + 6) {
			let row = (0..<g.width).map { out[$0, y] }
			guard let first = row.firstIndex(where: { $0 != nil }),
			      let last = row.lastIndex(where: { $0 != nil }), last - first >= 3 else { continue }
			let x = first + 1
			for dy in 0..<3 {
				for dx in 0..<3 {
					let yy = y + dy, xx = x + dx
					guard yy < g.height, xx < g.width, out[xx, yy] != nil else { continue }
					out[xx, yy] = dy == 0 || dx == 0 ? edge : color
				}
			}
			return out
		}
		return out
	}

	/// `frameOf`: one animation frame at native 16x32. `step` indexes the pose's cycle.
	static func frame(sheets: [Sheet], palette: Int, hueShift: Double, facing: Facing, pose: Pose, step: Int, badge: RGB?) -> Grid? {
		guard !sheets.isEmpty else { return nil }
		let sheet = sheets[((palette % sheets.count) + sheets.count) % sheets.count]
		let cycle = pose.cycle
		let frame = cycle[((step % cycle.count) + cycle.count) % cycle.count]
		let row: Int = switch facing {
		case .down: 0
		case .up: 1
		case .right, .left: 2
		}
		var g = hueRotate(extract(sheet, row: row, frame: frame, flip: facing == .left), degrees: hueShift)
		if let badge { g = pinBadge(g, color: badge) }
		return g
	}

	/// `TIERS` in `src/theme.ts`: the color a level pins to the shirt.
	static func tierColor(level: Int) -> RGB {
		let tiers: [(min: Int, color: RGB)] = [
			(1, RGB(r: 150, g: 158, b: 185)),
			(5, RGB(r: 130, g: 190, b: 140)),
			(8, RGB(r: 110, g: 200, b: 190)),
			(11, RGB(r: 110, g: 200, b: 240)),
			(15, RGB(r: 120, g: 170, b: 250)),
			(20, RGB(r: 165, g: 150, b: 250)),
			(27, RGB(r: 215, g: 140, b: 235)),
			(37, RGB(r: 250, g: 150, b: 160)),
			(50, RGB(r: 255, g: 180, b: 100)),
			(68, RGB(r: 255, g: 225, b: 130)),
		]
		return tiers.last { level >= $0.min }?.color ?? tiers[0].color
	}

	/// The rows of a frame worth showing on a phone, which never has the room for legs.
	///
	/// Standing frames run from row 3 to 30 and the seated typing and reading frames
	/// from 6 to 31 (measured on all six sheets), because a seated body sits lower. Each
	/// window starts one row above its head, so the head stays put when a worker sits
	/// down or stands up, and the swap between poses does not make the row jump.
	static func cropTop(_ pose: Pose) -> Int { pose == .walk ? 2 : 5 }

	/// A frame as an image, `rows` tall from the pose's crop top.
	static func image(_ g: Grid, top: Int, rows: Int) -> CGImage? {
		let top = max(0, min(top, g.height - 1))
		let h = min(rows, g.height - top)
		var bytes = [UInt8](repeating: 0, count: g.width * h * 4)
		for y in 0..<h {
			for x in 0..<g.width {
				guard let p = g[x, y + top] else { continue }
				let i = (y * g.width + x) * 4
				bytes[i] = p.r
				bytes[i + 1] = p.g
				bytes[i + 2] = p.b
				bytes[i + 3] = 255
			}
		}
		guard let provider = CGDataProvider(data: Data(bytes) as CFData),
		      let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
		return CGImage(width: g.width, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: g.width * 4,
		               space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
		               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
	}
}
