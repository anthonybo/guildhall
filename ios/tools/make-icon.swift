// Draws the iPhone app's icon from the office's own sprite data: one worker's head and
// shoulders, nearest-neighbor at a whole number of pixels per sprite pixel, on a flat
// field. The same person who sits at a desk in the browser and stands in every home row.
//
//   swift ios/tools/make-icon.swift [palette]    (default palette 0)
//
// Writes three 1024px PNGs into ios/Guildhall/Resources/Assets.xcassets/AppIcon.appiconset/,
// the three appearances iOS 18+ asks for (Contents.json names them):
//  - AppIcon.png         the worker on the browser's gold, #FFD65C
//  - AppIcon-dark.png    the same worker on the system's dark grouped gray, #1C1C1E
//  - AppIcon-tinted.png  the worker in grays on black, which the home screen tints itself
//
// Reads assets/characters/char_N.png, the office's sheets (pixel-agents, MIT: the
// license ships in the app as Characters/LICENSE-pixel-agents.txt), and cuts them the
// way src/characters.ts and CharacterSprite.swift do: 16x32 frames, the down-facing row,
// alpha below half is transparent. Frame 1 is the standing pose a resting worker holds.
//
// Run by hand when the look changes; the PNGs are committed, so a build never needs it.
// Rules iOS sets rather than ones chosen here: the field fills the square with no
// rounded corners (iOS applies its own mask), and no alpha channel (the App Store and
// the home screen reject or fill an icon with one). One size: Xcode derives the rest.
import AppKit

let px = 1024
let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let palette = CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1]) ?? 0 : 0
let sheetURL = here.appendingPathComponent("../../assets/characters/char_\(palette).png")
let outDir = here.appendingPathComponent("../Guildhall/Resources/Assets.xcassets/AppIcon.appiconset")

// MARK: The sprite, cut as the office cuts it

/// Straight RGBA of the sheet, untouched by color management (the sheets carry no
/// profile, and the browser reads the raw bytes).
func decode(_ url: URL) -> (w: Int, h: Int, rgba: [UInt8]) {
	guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
	      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("cannot read \(url.path)") }
	let w = image.width, h = image.height
	var bytes = [UInt8](repeating: 0, count: w * h * 4)
	bytes.withUnsafeMutableBytes { buffer in
		guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
		                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
		                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
		else { fatalError("could not allocate the sheet") }
		ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
	}
	return (w, h, bytes)
}

typealias RGB = (r: UInt8, g: UInt8, b: UInt8)
let sheet = decode(sheetURL)
let frame = 1, frameW = 16, frameH = 32
/// One sprite pixel, nil where transparent. Row 0 of the sheet faces down.
func pixel(_ x: Int, _ y: Int) -> RGB? {
	guard x >= 0, x < frameW, y >= 0, y < frameH else { return nil }
	let i = (y * sheet.w + frame * frameW + x) * 4
	guard sheet.rgba[i + 3] >= 128 else { return nil }
	return (sheet.rgba[i], sheet.rgba[i + 1], sheet.rgba[i + 2])
}

// Head and shoulders: 22 rows from row 2, the app's own crop top for a standing worker
// (CharacterSprite.cropTop), so the icon is the top of the person in the rows. The top
// 16 rows were tried first and ended at the eyes: a tuft of hair with nobody under it.
let top = 2, rows = 22
let lit = (top..<top + rows).flatMap { y in (0..<frameW).compactMap { x in pixel(x, y) == nil ? nil : (x, y) } }
guard let minX = lit.map(\.0).min(), let maxX = lit.map(\.0).max() else { fatalError("frame \(frame) is empty") }
let minY = top, maxY = top + rows - 1
// 28 pixels a sprite pixel: 22 rows make 616 of 1024, inside the ~60% the system keeps
// clear of its mask on every shape it uses. A whole number, so no pixel smears.
let scale = 28
let ox = (px - (maxX - minX + 1) * scale) / 2
let oy = (px - (maxY - minY + 1) * scale) / 2

// MARK: Drawing

func render(field: RGB, gray: Bool, to name: String) {
	// A CGContext with no alpha (noneSkipLast), not an NSBitmapImageRep with hasAlpha:
	// false: AppKit cannot draw into a 3-sample bitmap, and that version wrote a valid,
	// all-black 1024px PNG without any error.
	guard let cg = CGContext(
		data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
		space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
	) else { fatalError("could not allocate the bitmap") }
	func fill(_ c: RGB, _ rect: CGRect) {
		cg.setFillColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
		cg.fill(rect)
	}
	fill(field, CGRect(x: 0, y: 0, width: px, height: px))
	for y in minY...maxY {
		for x in minX...maxX {
			guard var c = pixel(x, y) else { continue }
			if gray {
				// Rec. 709 luma: the tinted icon is a brightness map the system colors.
				let l = UInt8((0.2126 * Double(c.r) + 0.7152 * Double(c.g) + 0.0722 * Double(c.b)).rounded())
				c = (l, l, l)
			}
			// CoreGraphics counts y from the bottom.
			let row = y - minY, col = x - minX
			fill(c, CGRect(x: ox + col * scale, y: px - oy - (row + 1) * scale, width: scale, height: scale))
		}
	}
	guard let image = cg.makeImage() else { fatalError("could not finish the bitmap") }
	let rep = NSBitmapImageRep(cgImage: image)
	guard rep.pixelsWide == px, rep.pixelsHigh == px, !rep.hasAlpha,
	      let png = rep.representation(using: .png, properties: [:])
	else { fatalError("asked for an opaque \(px)px, got \(rep.pixelsWide)x\(rep.pixelsHigh) alpha=\(rep.hasAlpha)") }
	let out = outDir.appendingPathComponent(name)
	do { try png.write(to: out) } catch { fatalError("could not write \(out.path): \(error)") }
	print("wrote \(out.standardized.path)")
}

render(field: (0xFF, 0xD6, 0x5C), gray: false, to: "AppIcon.png")
render(field: (0x1C, 0x1C, 0x1E), gray: false, to: "AppIcon-dark.png")
render(field: (0, 0, 0), gray: true, to: "AppIcon-tinted.png")
