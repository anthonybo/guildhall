import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turning whatever a phone hands over into something `/api/upload` accepts.
///
/// The server takes PNG, JPEG, GIF or WebP, sniffed from the bytes, up to 10 MB
/// (`src/upload.ts:23,33-45`). An iPhone photo is neither: it is HEIC, 4032 px on its
/// long edge and several MB. So, as the browser does (`web/attach.ts:9-50`): anything
/// big or of another type is drawn again at most 2000 px long, onto white, as a JPEG
/// at 0.85; anything already accepted and small goes as it is, because a screenshot of
/// text is sharper as the original PNG than re-encoded.
///
/// Pure and nonisolated: it runs off the main actor, and is tested on bytes alone.
enum ImagePrep {
	/// What the server's sniffer recognizes (`src/upload.ts:33-45`).
	enum Kind: String, Sendable {
		case png, jpeg, gif, webp
	}

	/// The server's limit (`src/upload.ts:23`); a bigger body is cut off with 413.
	static let maxBytes = 10 * 1024 * 1024
	/// Long edge, in pixels. Claude scales anything bigger down itself, so more only
	/// costs upload time over a phone connection (`web/attach.ts:9-12`).
	static let maxSide = 2000
	/// Under this, and already an accepted type and size, a file goes untouched
	/// (`web/attach.ts:14-16`).
	static let keepBytes = 1_500_000
	/// The browser's `canvas.toBlob(…, 'image/jpeg', 0.85)`. The lower steps exist only
	/// so the 10 MB limit is a guarantee rather than an expectation: at 2000 px a photo
	/// is a few hundred KB, and even random noise stays well under the limit
	/// (ComposerImageTests).
	static let qualities: [Double] = [0.85, 0.7, 0.5, 0.3]

	enum Failure: Error, Equatable, Sendable {
		/// Not something iOS can decode as a picture.
		case notAnImage
		/// Still over 10 MB after every step down. Not expected; here so it is refused on
		/// the phone instead of half-uploaded and cut off.
		case tooLarge

		var message: String {
			switch self {
			case .notAnImage: "That is not a picture this iPhone can read."
			case .tooLarge: "That picture is too large to send, even made smaller."
			}
		}
	}

	/// The server's sniff, byte for byte: the first 12 bytes decide, never a file name
	/// or a declared type.
	static func kind(of data: Data) -> Kind? {
		guard data.count >= 12 else { return nil }
		let b = [UInt8](data.prefix(12))
		if b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return .png }
		if b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return .jpeg }
		if Array(b[0..<4]) == Array("GIF8".utf8) { return .gif }
		if Array(b[0..<4]) == Array("RIFF".utf8), Array(b[8..<12]) == Array("WEBP".utf8) { return .webp }
		return nil
	}

	/// Bytes the server will accept for `data`, made smaller or converted if needed.
	static func prepare(_ data: Data) throws -> Data {
		let accepted = kind(of: data) != nil
		guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
			let (width, height) = pixelSize(source)
		else {
			// Not decodable here, but the server's own sniff says it is one of its types:
			// let the server decide, as the browser does when it cannot decode a file.
			if accepted, data.count <= maxBytes { return data }
			throw Failure.notAnImage
		}
		let longest = max(width, height)
		if accepted, longest <= maxSide, data.count <= keepBytes { return data }
		guard let image = redraw(source, longest: min(longest, maxSide)) else { throw Failure.notAnImage }
		for quality in qualities {
			if let jpeg = encodeJPEG(image, quality: quality), jpeg.count <= maxBytes { return jpeg }
		}
		throw Failure.tooLarge
	}

	/// A small JPEG for the chip, `side` px on its long edge, upright.
	static func thumbnail(_ data: Data, side: Int) -> Data? {
		guard let source = CGImageSourceCreateWithData(data as CFData, nil),
			let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions(side) as CFDictionary)
		else { return nil }
		return encodeJPEG(image, quality: 0.8)
	}

	private static func pixelSize(_ source: CGImageSource) -> (Int, Int)? {
		guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
			let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
			w > 0, h > 0
		else { return nil }
		return (w, h)
	}

	/// With the transform: a camera photo stores its pixels sideways and an EXIF
	/// orientation, which a JPEG drawn from raw pixels would lose, arriving rotated.
	private static func thumbnailOptions(_ side: Int) -> [CFString: Any] {
		[
			kCGImageSourceCreateThumbnailFromImageAlways: true,
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceThumbnailMaxPixelSize: side,
		]
	}

	/// Scaled to `longest` and flattened onto white: a transparent PNG flattened onto
	/// JPEG's black is unreadable (`web/attach.ts:42-44`).
	private static func redraw(_ source: CGImageSource, longest: Int) -> CGImage? {
		guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions(longest) as CFDictionary),
			let context = CGContext(
				data: nil, width: scaled.width, height: scaled.height, bitsPerComponent: 8, bytesPerRow: 0,
				space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
		else { return nil }
		let rect = CGRect(x: 0, y: 0, width: scaled.width, height: scaled.height)
		context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
		context.fill(rect)
		context.draw(scaled, in: rect)
		return context.makeImage()
	}

	private static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
		let out = NSMutableData()
		guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
		CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
		guard CGImageDestinationFinalize(dest) else { return nil }
		return out as Data
	}
}
