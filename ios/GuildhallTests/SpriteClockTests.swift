import Foundation
import SwiftUI
import Testing

@testable import Guildhall

/// The one clock the animated sprites share (`CharacterLook.clock`), read through the
/// schedule's own `entries`, which is what `TimelineView` redraws on.
struct SpriteClockTests {
	static let start = Date(timeIntervalSinceReferenceDate: 815_000_000.04)

	/// How far each tick is from the nearest `beat` boundary, as a share of the beat.
	static func offsets(every seconds: TimeInterval, from start: Date, count: Int) -> [Double] {
		CharacterLook.clock(every: seconds).entries(from: start, mode: .normal).prefix(count).map {
			let x = $0.timeIntervalSinceReferenceDate / CharacterLook.frameSeconds
			return abs(x - x.rounded())
		}
	}

	@Test func viewsThatAppearAtDifferentMomentsTickTogether() {
		// Started from `.now`, as before, two views 0.17 s apart tick 0.17 s apart forever.
		for later in [0.0, 0.17, 0.29, 7.31] {
			let off = Self.offsets(every: CharacterLook.frameSeconds, from: Self.start.addingTimeInterval(later), count: 50)
			#expect(off.allSatisfy { $0 < 0.01 }, "a view that appeared \(later) s later ticks off the beat")
		}
	}

	@Test func everyTickDrawsTheNextFrame() {
		for seconds in [CharacterLook.frameSeconds, 0.6, 1.0] {
			let dates = CharacterLook.clock(every: seconds).entries(from: Self.start, mode: .normal).prefix(5000)
			let frames = dates.map { CharacterLook.ticks($0, every: seconds) }
			let steps = Set(zip(frames, frames.dropFirst()).map { $1 - $0 })
			#expect(steps == [1], "a repeated or skipped frame at \(seconds) s: \(steps)")
		}
	}
}
