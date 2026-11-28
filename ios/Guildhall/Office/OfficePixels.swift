import SwiftUI

/// The office's pictures as images, made once each. A lit monitor has four code frames
/// and two caret states per seed and tool, so the key space stays small and nothing is
/// evicted, as with the workers' frames.
@MainActor
enum OfficeImages {
	private static var cache: [String: CGImage] = [:]

	static func image(_ key: String, _ make: () -> CharacterSprite.Grid) -> CGImage? {
		if let hit = cache[key] { return hit }
		let grid = make()
		guard let image = CharacterSprite.image(grid, top: 0, rows: grid.height) else { return nil }
		cache[key] = image
		return image
	}

	static func monitor(_ look: DeskLook, seed: Int, frame: Int) -> CGImage? {
		let lit = look.screen != .off
		// An unlit screen is static, so its frame is pinned, as `monitorKey` does.
		let frame = lit ? frame % 4 : 0
		let key = "mon:\(lit):\(frame):\(seed):\(look.kind.rawValue):\(look.agent ?? "")"
		return image(key) { OfficeArt.monitor(lit: lit, frame: frame, seed: seed, kind: look.kind, agent: look.agent) }
	}
}

extension Color {
	/// One of the office's own colors, which are sRGB values from the browser and the same
	/// in light and dark mode: the room is a place, not chrome.
	init(_ c: CharacterSprite.RGB) {
		self.init(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
	}
}

/// A picture placed on a desk at whole sprite pixels, nearest-neighbor.
struct PixelImage: View {
	let image: CGImage?
	let x: Int
	let y: Int
	let scale: Int

	var body: some View {
		if let image {
			Image(decorative: image, scale: 1)
				.resizable()
				.interpolation(.none)
				.frame(width: CGFloat(image.width * scale), height: CGFloat(image.height * scale))
				.offset(x: CGFloat(x * scale), y: CGFloat(y * scale))
		}
	}
}

/// Pressed: the desk dims, as a row highlights.
struct OfficeDeskPressStyle: ButtonStyle {
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.opacity(configuration.isPressed ? 0.6 : 1)
	}
}
