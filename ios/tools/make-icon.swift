// Draws the iPhone app's icon: the same slate plate and `building.columns.fill`
// glyph as the menu bar app (swift/icon.swift), so the two read as one product.
//
//   swift ios/tools/make-icon.swift    (writes ios/Guildhall/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png)
//
// Run by hand when the look changes; the PNG is committed, so a build never needs
// it. Differences from the Mac icon, both required by iOS rather than chosen:
//  - the plate fills the whole square with no rounded corners or margin, because
//    iOS applies its own mask, and
//  - no transparency, because the App Store and the home screen reject or fill an
//    icon with an alpha channel.
// One 1024px image: Xcode 14+ derives every other size from it.
//
// A PLACEHOLDER: Apple's SF Symbols license does not allow a symbol in an app
// icon, which is fine for a personally installed build and not for anything
// distributed. Replace the glyph with an original drawing before that.
import AppKit

let px = 1024
let out = CommandLine.arguments.count > 1
	? CommandLine.arguments[1]
	: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
		.appendingPathComponent("../Guildhall/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png").path

// Exact pixel size, not lockFocus(): see swift/icon.swift for the Retina 2x trap.
//
// A CGContext with no alpha (noneSkipLast), not an NSBitmapImageRep with
// hasAlpha: false: AppKit cannot draw into a 3-sample bitmap, and that version
// wrote a valid, all-black 1024px PNG without any error.
guard let cg = CGContext(
	data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
	space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
) else { fatalError("could not allocate the bitmap") }
let size = CGFloat(px)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)

let square = NSRect(x: 0, y: 0, width: size, height: size)
// The menu bar icon's colors, top to bottom.
NSGradient(colors: [
	NSColor(calibratedRed: 0.16, green: 0.20, blue: 0.27, alpha: 1),
	NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.13, alpha: 1),
])?.draw(in: square, angle: -90)

// The glyph takes about the same share of the visible plate as on the Mac icon,
// whose plate is inset by 8.5% on each side before its own 19% glyph margin.
let glyphBox = square.insetBy(dx: size * 0.24, dy: size * 0.24)
let config = NSImage.SymbolConfiguration(pointSize: glyphBox.height, weight: .medium)
	.applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
guard let symbol = NSImage(systemSymbolName: "building.columns.fill", accessibilityDescription: "guildhall")?
	.withSymbolConfiguration(config)
else { fatalError("building.columns.fill is missing from this macOS") }
let s = symbol.size
let scale = min(glyphBox.width / s.width, glyphBox.height / s.height)
let drawn = NSSize(width: s.width * scale, height: s.height * scale)
symbol.draw(in: NSRect(
	x: glyphBox.midX - drawn.width / 2, y: glyphBox.midY - drawn.height / 2,
	width: drawn.width, height: drawn.height))
NSGraphicsContext.restoreGraphicsState()

guard let image = cg.makeImage() else { fatalError("could not finish the bitmap") }
let rep = NSBitmapImageRep(cgImage: image)
guard rep.pixelsWide == px, rep.pixelsHigh == px, !rep.hasAlpha,
	let png = rep.representation(using: .png, properties: [:])
else {
	fatalError("asked for an opaque \(px)px, got \(rep.pixelsWide)x\(rep.pixelsHigh) alpha=\(rep.hasAlpha)")
}
try png.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
