import SwiftUI
import UIKit

/// The decoded sheets and every frame made from them, made once each.
///
/// A frame is a 16x24 bitmap that costs a hue rotation to make, and a typing worker asks
/// for one of the same two every 0.3 s, so they are kept by their full description. The
/// key space is tiny (six sheets, a handful of hue shifts, two frames per pose), which is
/// why nothing is ever evicted.
@MainActor
enum CharacterImages {
	private static var sheets: [CharacterSprite.Sheet]?
	private static var cache: [String: CGImage] = [:]

	/// From the asset catalog as data sets, not image sets: a data set hands back the PNG's
	/// own bytes, where an image set may be recompressed or color-converted at build time.
	static func loadSheets() -> [CharacterSprite.Sheet] {
		if let sheets { return sheets }
		let loaded = (0..<CharacterSprite.sheetCount).compactMap { i in
			NSDataAsset(name: "char_\(i)").flatMap { CharacterSprite.decode($0.data) }
		}
		sheets = loaded
		return loaded
	}

	static func image(_ look: CharacterLook, step: Int, rows: Int) -> CGImage? {
		let cycle = look.pose.cycle
		let frame = ((step % cycle.count) + cycle.count) % cycle.count
		let badge = look.badge.map { "\($0.r).\($0.g).\($0.b)" } ?? "-"
		let key = "\(look.palette):\(look.hueShift):\(look.facing):\(look.pose):\(frame):\(badge):\(rows)"
		if let hit = cache[key] { return hit }
		guard let grid = CharacterSprite.frame(sheets: loadSheets(), palette: look.palette, hueShift: look.hueShift,
		                                       facing: look.facing, pose: look.pose, step: frame, badge: look.badge),
		      let image = CharacterSprite.image(grid, top: CharacterSprite.cropTop(look.pose), rows: rows) else { return nil }
		cache[key] = image
		return image
	}
}

/// One session's worker, pixel for pixel: whole sprite pixels only (an integer number of
/// points each, nearest-neighbor), because pixel art scaled by 2.5 smears into mud.
struct CharacterView: View {
	let look: CharacterLook
	let id: String
	/// Points per sprite pixel at the default text size. Grows with Dynamic Type, in whole
	/// steps only.
	let scale: Int
	/// How many sprite rows to show from the crop top: 24 is head to knees, 16 head and
	/// shoulders.
	var rows = 24
	/// Off while the screen is not on top: a worker nobody can see should not tick.
	var active = true

	@ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	private var pointScale: CGFloat { CGFloat(max(scale, Int((CGFloat(scale) * textScale).rounded()))) }

	var body: some View {
		Group {
			// A clock only for a worker who is moving: a still one has nothing to redraw,
			// and with Reduce Motion it holds its first frame.
			if look.animated && active && !reduceMotion {
				TimelineView(CharacterLook.clock(every: CharacterLook.frameSeconds)) { context in
					sprite(step: look.step(at: context.date, id: id))
				}
			} else {
				sprite(step: look.animated ? 0 : look.restingStep)
			}
		}
		.frame(width: CGFloat(CharacterSprite.frameWidth) * pointScale, height: CGFloat(rows) * pointScale)
		.accessibilityHidden(true)
	}

	@ViewBuilder private func sprite(step: Int) -> some View {
		if let image = CharacterImages.image(look, step: step, rows: rows) {
			Image(decorative: image, scale: 1)
				.resizable()
				.interpolation(.none)
		} else {
			Color.clear
		}
	}
}

extension CharacterLook {
	/// The clock every animated sprite redraws on, counted from one fixed instant rather
	/// than from when each view appeared. Started from `.now`, each worker and desk screen
	/// ticked on its own phase: the Office measured 8.1 redraws a second (median gap
	/// 82 ms, simulator, Release) where one shared beat is 3.3, and every redraw is a
	/// display commit.
	static func clock(every seconds: TimeInterval) -> PeriodicTimelineSchedule {
		.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: seconds)
	}
}
