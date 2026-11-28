import Foundation
import Testing

@testable import Guildhall

/// The break room's goings-on (`OfficeLife`), checked over a minute of moments.
@MainActor
struct OfficeLifeTests {
	static let room = OfficeLife.Room(top: 200, width: 188, height: OfficeLife.depth)
	static let minute = stride(from: 815_000_000.0, to: 815_000_060.0, by: CharacterLook.frameSeconds).map { $0 }

	static func resting(done: Int, idle: Int) -> [Session] {
		OfficePlanTests.many(done, "done") + OfficePlanTests.many(idle, "parked").map {
			var s = $0
			s = Session(id: "idle-" + s.id)
			s.stateRaw = "parked"
			return s
		}
	}

	@Test func theRoomIsBusyWhateverTheMix() {
		let cast = OfficeLife.cast(Self.resting(done: 6, idle: 3))
		let roles = cast.map(\.role)
		#expect(roles.filter { if case .nap = $0 { true } else { false } }.count == 2, "the couch seats two")
		#expect(roles.contains(.pingPong(side: 0)) && roles.contains(.pingPong(side: 1)))
		#expect(roles.contains(.chat(side: 0)) && roles.contains(.chat(side: 1)))
		#expect(roles.filter { if case .wander = $0 { true } else { false } }.count == 3)
		#expect(Set(cast.map(\.id)).count == 9, "everyone once")
		// The person's office when it showed a conga line: eight parked. Now a game, a
		// conversation, two naps and two walkers.
		let parked = OfficeLife.cast(Self.resting(done: 0, idle: 8)).map(\.role)
		#expect(parked.prefix(6) == [.pingPong(side: 0), .pingPong(side: 1), .chat(side: 0), .chat(side: 1), .nap(seat: 0), .nap(seat: 1)])
		#expect(parked.dropFirst(6) == [.wander(lap: 0, of: 2), .wander(lap: 1, of: 2)])
		// The dozen: the two finished play; the two idle chat.
		let dozen = OfficeLife.cast(OfficeSnapshotTests.sessions.filter { [.finished, .idle].contains(SessionGroup($0.state)) })
		#expect(dozen.map(\.role) == [.pingPong(side: 0), .pingPong(side: 1), .chat(side: 0), .chat(side: 1)])
		// One alone has nobody to play with, so walks.
		#expect(OfficeLife.cast(Self.resting(done: 1, idle: 0)).map(\.role) == [.wander(lap: 0, of: 1)])
	}

	@Test func everyoneStaysInTheBreakRoomAndOffTheTable() {
		let r = Self.room
		let t = OfficeLife.table(r)
		let cast = OfficeLife.cast(Self.resting(done: 7, idle: 2))
		for time in Self.minute {
			for m in cast {
				let f = OfficeLife.frame(m.role, id: m.id, room: r, at: time)
				#expect(f.x >= 0 && f.x + 16 <= r.width && f.y >= r.top && f.y + 32 <= r.top + r.height, "\(m.role) at \(f.x),\(f.y)")
				// Feet (the sprite's bottom eight rows) never on the table top.
				let feet = (x: f.x + 4, y: f.y + 24, w: 8, h: 8)
				let onTable = feet.x < t.x + t.w && t.x < feet.x + feet.w && feet.y < t.y + t.h && t.y < feet.y + feet.h
				#expect(!onTable, "\(m.role) stands on the table at \(f.x),\(f.y)")
			}
		}
	}

	@Test func walkersWalkAndDoNotWalkAsOne() {
		let r = Self.room
		let a = Self.minute.map { OfficeLife.frame(.wander(lap: 0, of: 2), id: "a", room: r, at: $0) }
		let b = Self.minute.map { OfficeLife.frame(.wander(lap: 1, of: 2), id: "b", room: r, at: $0) }
		#expect(Set(a.map { "\($0.x),\($0.y)" }).count > 20, "a walker goes places")
		#expect(Set(a.map(\.facing)).count >= 3, "and turns to go there")
		let together = zip(a, b).filter { $0.x == $1.x && $0.y == $1.y }.count
		#expect(together < a.count / 10, "two walkers share a spot \(together) of \(a.count) moments")
	}

	@Test func theRallyCrossesTheTableAndTheTalkTakesTurns() {
		let r = Self.room
		let t = OfficeLife.table(r)
		let xs = Self.minute.map { OfficeLife.ball(r, at: $0).x }
		#expect(xs.allSatisfy { $0 >= t.x && $0 + 2 <= t.x + t.w })
		#expect(xs.max()! - xs.min()! > t.w / 2, "the ball goes end to end")
		let left = Self.minute.map { OfficeLife.frame(.chat(side: 0), id: "a", room: r, at: $0).mark }
		let right = Self.minute.map { OfficeLife.frame(.chat(side: 1), id: "b", room: r, at: $0).mark }
		#expect(zip(left, right).allSatisfy { ($0 == .talking) != ($1 == .talking) }, "one speaks at a time")
		#expect(left.contains(.talking) && right.contains(.talking))
	}

	@Test func theSameMomentLooksTheSame() {
		let f = { OfficeLife.frame(.wander(lap: 2, of: 3), id: "x", room: Self.room, at: 815_000_031.2) }
		#expect(f() == f())
	}
}
