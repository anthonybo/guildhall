import Foundation
import Testing

@testable import Guildhall

/// What the office costs, in CPU time of the calling thread (CLAUDE.md: wall clock is
/// meaningless under load), median of 7 runs after a warm-up.
///
/// The screen as a whole was measured too, which a unit test cannot do: a Release build
/// in the iOS 26.1 simulator, the real sessions of the day (one at work, eight parked, so
/// eight people moving in the break room), the app held still 45 s on each screen, its CPU
/// read from `ps` (load average 22-48), 2026-11-27:
///
/// | screen | CPU, share of one core, run 1 | run 2 |
/// |---|---|---|
/// | List | 1.00% | 1.36% |
/// | Office (this one) | 1.84% | 1.47% |
/// | Office before, the card grid, nobody moving away from a desk | 1.62% (an earlier day) | |
///
/// So the moving break room costs about what the still card grid did, within this
/// machine's noise: one painted picture instead of a view and a clock per desk paid for
/// the people. In that Release build the paint logged `office paint 7.18 cpu-ms (9
/// sessions)` once on opening the Office and not again in the next 20 s.
///
/// The ceilings below are loose on purpose: they catch a doubling (a repaint per tick,
/// a cache that never hits), not weather. Set TEST_RUNNER_OFFICE_PERF_OUT=<file> to have
/// the numbers written out.
@MainActor
struct OfficePerfTests {
	static func median(_ body: () -> Void) -> Double {
		body()
		return (0..<7).map { _ in TerminalRenderPerfTests.cpuMS(body) }.sorted()[3]
	}

	@Test func theRoomIsCheapToPaintAndPaintedOnce() throws {
		var lines: [String] = []
		for (name, sessions) in [("dozen", OfficeSnapshotTests.sessions), ("mostly parked", OfficeSnapshotTests.mostlyParked)] {
			let plan = OfficePlan(width: 188, sessions: sessions)
			let paint = Self.median { _ = OfficePaint.paint(plan, sessions) }
			// The view asks for the picture on every update; only a change repaints.
			_ = OfficePaint.image(plan, sessions)
			let first = OfficePaint.image(plan, sessions)
			let hit = Self.median { _ = OfficePaint.image(plan, sessions) }
			#expect(OfficePaint.image(plan, sessions) === first, "the same picture, not a new one")
			let tick = Self.median {
				let cast = OfficeLife.cast(sessions.filter { [.finished, .idle].contains(SessionGroup($0.state)) })
				for m in cast { _ = OfficeLife.frame(m.role, id: m.id, room: plan.lounge, at: 815_000_000) }
			}
			lines.append(String(format: "%@: paint %.2f, cached %.3f, a tick's positions %.3f cpu-ms", name, paint, hit, tick))
			// Measured in this Debug build (the tests run unoptimized), load 6-34: paint
			// 25.2-30.5, cached 0.10-0.23, a tick's positions 0.04-0.07. Ceilings at about
			// two and a half times the worst.
			#expect(paint < 80, "painting \(name) took \(paint) cpu-ms")
			#expect(hit < 2, "a cache hit for \(name) took \(hit) cpu-ms")
			#expect(tick < 1, "placing \(name)'s break room took \(tick) cpu-ms")
		}
		if let out = ProcessInfo.processInfo.environment["OFFICE_PERF_OUT"] {
			try lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
		}
	}
}
