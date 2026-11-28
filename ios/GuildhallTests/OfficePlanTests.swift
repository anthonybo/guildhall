import Foundation
import Testing

@testable import Guildhall

/// Where the office puts everyone (`OfficePlan`), without drawing it.
@MainActor
struct OfficePlanTests {
	static let dozen = OfficeSnapshotTests.sessions
	/// A 393-point iPhone at two points a pixel, less the margins.
	static let phone = 188

	static func many(_ n: Int, _ state: String) -> [Session] {
		(0..<n).map { i in
			var s = Session(id: String(format: "00000000-0000-4000-8000-%012d", 100 + i))
			s.stateRaw = state
			s.proj = "p\(i)"
			s.doing = "Doing \(i)"
			return s
		}
	}

	@Test func everyoneIsInTheRoomExactlyOnceAndTappable() {
		for sessions in [Self.dozen, Self.many(30, "working"), Self.many(9, "needs") + Self.many(7, "done"), []] {
			let plan = OfficePlan(width: Self.phone, sessions: sessions)
			// The break room's people are placed moment by moment (`OfficeLifeTests`).
			#expect((plan.people.map(\.id) + plan.loungers).sorted() == sessions.map(\.id).sorted())
			#expect((plan.hits.map(\.id) + plan.loungers).sorted() == sessions.map(\.id).sorted())
		}
	}

	@Test func whoGoesWhere() {
		let plan = OfficePlan(width: Self.phone, sessions: Self.dozen)
		let top = Dictionary(plan.zones.map { ($0.zone, $0.top) }, uniquingKeysWith: { a, _ in a })
		func zone(_ id: String) -> OfficePlan.Zone? {
			if plan.loungers.contains(id) { return .breakRoom }
			guard let p = plan.people.first(where: { $0.id == id }) else { return nil }
			if p.y >= top[.yours]! { return .yours }
			if p.y >= top[.breakRoom]! { return .breakRoom }
			return .work
		}
		for s in Self.dozen {
			let expected: OfficePlan.Zone = switch SessionGroup(s.state) {
			case .needsYou: .yours
			case .working: .work
			case .finished, .idle: .breakRoom
			}
			#expect(zone(s.id) == expected, "\(s.displayName) (\(s.stateRaw ?? ""))")
		}
		// Seated at a desk only while working.
		for p in plan.people {
			let working = SessionGroup(Self.dozen.first { $0.id == p.id }!.state) == .working
			#expect((p.pose == .seated) == working)
		}
	}

	/// Each question is drawn in full in its own bubble: the one thing the room is for.
	@Test func everyoneWaitingHasTheirQuestionInABubble() {
		let plan = OfficePlan(width: Self.phone, sessions: Self.dozen)
		// In the list's order, which puts an error ahead of a question.
		let waiting = OfficeOrder.sections(Self.dozen).first { $0.group == .needsYou }!.sessions
		let bubbles = plan.labels.filter { $0.kind == .speech }
		#expect(bubbles.map(\.id) == waiting.map(\.id))
		#expect(bubbles.map(\.text) == waiting.map { $0.activity! })
	}

	@Test func tapTargetsDoNotOverlapAndStayInTheRoom() {
		for sessions in [Self.dozen, Self.many(30, "working") + Self.many(8, "needs") + Self.many(11, "parked")] {
			for width in [172, Self.phone, 205, 360] {
				let plan = OfficePlan(width: width, sessions: sessions)
				for (i, a) in plan.hits.enumerated() {
					#expect(a.x >= 0 && a.y >= 0 && a.x + a.w <= width && a.y + a.h <= plan.height, "\(a) outside \(width)x\(plan.height)")
					for b in plan.hits[(i + 1)...] {
						let apart = a.x + a.w <= b.x || b.x + b.w <= a.x || a.y + a.h <= b.y || b.y + b.h <= a.y
						#expect(apart, "\(a) overlaps \(b) at \(width)")
					}
				}
			}
		}
	}

	@Test func anEmptyOfficeStillHasDesksAndSaysNobodyNeedsYou() {
		let plan = OfficePlan(width: Self.phone, sessions: [])
		#expect(plan.desks.count == (Self.phone - 8) / OfficePlan.deskWidth)
		#expect(plan.desks.allSatisfy { $0.id == nil })
		#expect(plan.labels.contains { $0.text == "Nobody needs you" })
		#expect(!OfficePlan(width: Self.phone, sessions: Self.dozen).labels.contains { $0.text == "Nobody needs you" })
	}

	/// More people make the room taller, never cramped: a desk row per five workers.
	@Test func aBiggerTeamGrowsTheRoom() {
		let small = OfficePlan(width: Self.phone, sessions: Self.many(5, "working"))
		let big = OfficePlan(width: Self.phone, sessions: Self.many(11, "working"))
		#expect(big.height == small.height + 2 * OfficePlan.deskRow)
	}
}
