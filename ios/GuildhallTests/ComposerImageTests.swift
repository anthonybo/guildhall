import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Guildhall

/// `ImagePrep`: whatever a phone hands over becomes something `/api/upload` accepts —
/// a sniffable PNG, JPEG, GIF or WebP, at most 10 MB.
struct ComposerImageTests {
	/// An image of `width` x `height`, encoded as `type`. `noise` fills it with random
	/// pixels, the worst case for a JPEG's size; otherwise a flat color, or clear.
	static func image(_ type: UTType, width: Int, height: Int, noise: Bool = false, clear: Bool = false) throws -> Data {
		let context = try #require(CGContext(
			data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
			space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
		if noise, let pixels = context.data {
			let bytes = pixels.bindMemory(to: UInt32.self, capacity: width * height)
			var rng = SystemRandomNumberGenerator()
			for i in 0..<(width * height) { bytes[i] = UInt32.random(in: 0...UInt32.max, using: &rng) | 0xFF00_0000 }
		} else if !clear {
			context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
			context.fill(CGRect(x: 0, y: 0, width: width, height: height))
		}
		let image = try #require(context.makeImage())
		let out = NSMutableData()
		let dest = try #require(CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil))
		CGImageDestinationAddImage(dest, image, nil)
		try #require(CGImageDestinationFinalize(dest))
		return out as Data
	}

	static func size(_ data: Data) throws -> (Int, Int) {
		let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
		let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
		return (try #require(props[kCGImagePropertyPixelWidth] as? Int), try #require(props[kCGImagePropertyPixelHeight] as? Int))
	}

	// MARK: The sniff

	@Test func sniffsTheFourTypesTheServerTakesFromTheBytes() throws {
		#expect(ImagePrep.kind(of: try Self.image(.png, width: 4, height: 4)) == .png)
		#expect(ImagePrep.kind(of: try Self.image(.jpeg, width: 4, height: 4)) == .jpeg)
		#expect(ImagePrep.kind(of: try Self.image(.gif, width: 4, height: 4)) == .gif)
		// WebP has no encoder in ImageIO; the server's own signature (`src/upload.ts:42`).
		#expect(ImagePrep.kind(of: Data("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)) == .webp)
		#expect(ImagePrep.kind(of: try Self.image(.tiff, width: 4, height: 4)) == nil)
		#expect(ImagePrep.kind(of: Data("GIF8".utf8)) == nil, "under 12 bytes is nothing, as on the server")
		#expect(ImagePrep.kind(of: Data("not a picture at all".utf8)) == nil)
	}

	// MARK: Preparing

	@Test func aSmallAcceptedPictureGoesUntouched() throws {
		// A screenshot of text is sharper as its own PNG than re-encoded.
		let png = try Self.image(.png, width: 800, height: 600)
		#expect(try ImagePrep.prepare(png) == png)
	}

	@Test func aLargePhotoBecomesAJPEGUnderTheLimitAt2000Pixels() throws {
		let big = try Self.image(.png, width: 4032, height: 3024, noise: true)
		#expect(big.count > ImagePrep.maxBytes, "the fixture has to be over the limit to prove anything")
		let out = try ImagePrep.prepare(big)
		#expect(ImagePrep.kind(of: out) == .jpeg)
		#expect(out.count <= ImagePrep.maxBytes)
		let (w, h) = try Self.size(out)
		#expect(max(w, h) == ImagePrep.maxSide)
		#expect(w == 2000 && h == 1500, "the shape is kept")
	}

	@Test func aTypeTheServerRefusesIsConverted() throws {
		// HEIC is what an iPhone's camera writes; TIFF stands in where the simulator
		// cannot encode HEIC. Both are decodable here and refused by the server.
		var inputs = [try Self.image(.tiff, width: 300, height: 200)]
		if let heic = try? Self.image(.heic, width: 300, height: 200) { inputs.append(heic) }
		for input in inputs {
			#expect(ImagePrep.kind(of: input) == nil)
			let out = try ImagePrep.prepare(input)
			#expect(ImagePrep.kind(of: out) == .jpeg)
			let (w, h) = try Self.size(out)
			#expect(w == 300 && h == 200, "small enough already, so not scaled")
		}
	}

	@Test func transparencyIsFlattenedOntoWhiteNotBlack() throws {
		// Converted (TIFF), fully clear: a JPEG drawn with no background reads as black.
		let out = try ImagePrep.prepare(try Self.image(.tiff, width: 40, height: 40, clear: true))
		let source = try #require(CGImageSourceCreateWithData(out as CFData, nil))
		let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
		var pixel = [UInt8](repeating: 0, count: 4)
		let context = try #require(CGContext(
			data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
			space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
		context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
		#expect(pixel[0] > 240 && pixel[1] > 240 && pixel[2] > 240, "got \(pixel)")
	}

	@Test func somethingThatIsNotAPictureIsRefusedOnThePhone() {
		#expect(throws: ImagePrep.Failure.notAnImage) { try ImagePrep.prepare(Data(repeating: 7, count: 5000)) }
	}

	@Test func theThumbnailIsSmall() throws {
		let thumb = try #require(ImagePrep.thumbnail(try Self.image(.png, width: 3000, height: 1000), side: 132))
		let (w, h) = try Self.size(thumb)
		#expect(w == 132 && h == 44)
	}
}
