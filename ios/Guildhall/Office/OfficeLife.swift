import Foundation

/// What everyone in the break room is doing at a given moment: a pure function of time,
/// so the room needs no simulation state, costs nothing while nobody looks, and two
/// phones show the same rally.
///
/// "When they are not working they are just standing still doing nothing.. they should
/// be moving around talk to another or in a break room or playing ping pong." The
/// browser's room does the same (`src/office/sim.ts`: kitchen, couch, ping-pong table,
/// conversations). The finished play, chat and fetch coffee; the idle nap on the couch.
enum OfficeLife {
	/// The break room's floor, in room pixels.
	struct Room: Equatable, Sendable {
		let top: Int
		let width: Int
		let height: Int
	}

	enum Role: Equatable, Sendable {
		case nap(seat: Int)
		case pingPong(side: Int)
		case chat(side: Int)
		/// The `lap`th of `of` walkers, spaced evenly round the loop.
		case wander(lap: Int, of: Int)
	}

	enum Mark: Equatable, Sendable { case talking, asleep }

	/// One person at one moment: where the sprite goes and which frame it shows.
	struct Frame: Equatable, Sendable {
		let x: Int
		let y: Int
		let facing: CharacterSprite.Facing
		let pose: CharacterSprite.Pose
		let step: Int
		var mark: Mark?
	}

	/// Who does what, so the room is busy whatever the mix: two play ping pong and two
	/// talk (the finished first, as the more awake), two of the idle nap on the couch, and
	/// everyone else walks the room with a stop at the coffee machine.
	///
	/// The idle used to all go to the couch or walk: the person's office, one at work and
	/// eight parked, came out as two nappers and six walkers in a conga line.
	static func cast(_ resting: [Session]) -> [(id: String, role: Role)] {
		var queue = resting.filter { SessionGroup($0.state) != .idle } + resting.filter { SessionGroup($0.state) == .idle }
		var out: [(String, Role)] = []
		func take(_ role: Role) { out.append((queue.removeFirst().id, role)) }
		if queue.count >= 2 { take(.pingPong(side: 0)); take(.pingPong(side: 1)) }
		if queue.count >= 2 { take(.chat(side: 0)); take(.chat(side: 1)) }
		var seat = 0
		queue.removeAll { s in
			guard seat < 2, SessionGroup(s.state) == .idle else { return false }
			out.append((s.id, .nap(seat: seat)))
			seat += 1
			return true
		}
		for (i, s) in queue.enumerated() { out.append((s.id, .wander(lap: i, of: queue.count))) }
		return out
	}

	// MARK: Where things are

	/// The break room's depth: the couch's row, then the table's. Set by what fits: a
	/// dozen sessions still fit one iPhone screen (`OfficeSnapshotTests`).
	static let depth = 88

	/// The ping-pong table: centered, below the couch's row.
	static func table(_ r: Room) -> (x: Int, y: Int, w: Int, h: Int) { (r.width / 2 - 14, r.top + 56, 36, 14) }

	static func coffeeSpot(_ r: Room) -> (x: Int, y: Int) { (r.width - OfficePlan.kitchen + 20, r.top + 20) }

	/// The walk: from the end of the couch to the coffee machine, down past the table's
	/// far end to watch the game, then up and back along the top. Back the short way it
	/// cut across the table's corner (`OfficeLifeTests`). Each walker starts a stretch
	/// further round, so two never walk as one.
	static func route(_ r: Room) -> [(x: Int, y: Int, wait: Double, facing: CharacterSprite.Facing?)] {
		let c = coffeeSpot(r)
		return [
			(r.width / 2 - 20, r.top + 18, 1.5, .down),
			(c.x, c.y, 4, .up),
			(r.width - 22, r.top + 50, 2, .left),
			(r.width - 22, r.top + 18, 0, nil),
		]
	}

	// MARK: When

	/// Walking speed, pixels a second: the browser's three 4-pixel tiles a second.
	static let speed = 12.0
	/// A rally's period: the ball crosses the table in half of it.
	static let rally = 1.2
	/// Turns in a conversation.
	static let turn = 2.4

	static func frame(_ role: Role, id: String, room r: Room, at t: TimeInterval) -> Frame {
		let tick = CharacterLook.ticks(Date(timeIntervalSinceReferenceDate: t), every: CharacterLook.frameSeconds)
		switch role {
		case .nap(let seat):
			return Frame(x: 14 + seat * 32, y: r.top + 2, facing: .down, pose: .reading, step: 0, mark: .asleep)
		case .pingPong(let side):
			let tb = table(r)
			// Swing as the ball reaches your end; stand ready otherwise.
			let phase = (t / rally).truncatingRemainder(dividingBy: 1)
			let swing = side == 0 ? phase < 0.15 : (phase >= 0.5 && phase < 0.65)
			return Frame(x: side == 0 ? tb.x - 15 : tb.x + tb.w - 1, y: tb.y - 16,
			             facing: side == 0 ? .right : .left, pose: .walk, step: swing ? 2 : 1)
		case .chat(let side):
			let speaking = Int(t / turn) % 2 == side
			// 26 apart, so their name tags (30 wide) do not run into each other.
			return Frame(x: side == 0 ? 4 : 30, y: r.top + 48, facing: side == 0 ? .right : .left, pose: .walk, step: 1,
			             mark: speaking ? .talking : nil)
		case .wander(let lap, let of):
			let stops = route(r)
			return walk(stops, at: t + Double(lap) * loop(stops) / Double(max(1, of)), tick: tick)
		}
	}

	/// Where a walker is `t` seconds into the loop: legs between stops at `speed`, a wait
	/// at each, round and round.
	static func walk(_ stops: [(x: Int, y: Int, wait: Double, facing: CharacterSprite.Facing?)], at t: TimeInterval, tick: Int) -> Frame {
		var legs: [(from: Int, to: Int, travel: Double)] = []
		for i in stops.indices {
			let a = stops[i], b = stops[(i + 1) % stops.count]
			legs.append((i, (i + 1) % stops.count, Double(abs(b.x - a.x) + abs(b.y - a.y)) / speed))
		}
		let lap = loop(stops)
		var left = t.truncatingRemainder(dividingBy: lap)
		if left < 0 { left += lap }
		for leg in legs {
			let a = stops[leg.from], b = stops[leg.to]
			if left < a.wait { return Frame(x: a.x, y: a.y, facing: a.facing ?? .down, pose: .walk, step: 1) }
			left -= a.wait
			if left < leg.travel {
				// Across first, then down or up, as people walk a room's grid.
				let done = left * speed
				let dx = b.x - a.x, dy = b.y - a.y
				let across = Double(abs(dx))
				let (x, y): (Double, Double) = done < across
					? (Double(a.x) + done * Double(dx.signum()), Double(a.y))
					: (Double(b.x), Double(a.y) + (done - across) * Double(dy.signum()))
				let facing: CharacterSprite.Facing = done < across ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
				return Frame(x: Int(x), y: Int(y), facing: facing, pose: .walk, step: tick)
			}
			left -= leg.travel
		}
		let a = stops[0]
		return Frame(x: a.x, y: a.y, facing: .down, pose: .walk, step: 1)
	}

	/// Seconds for one time round `stops`.
	static func loop(_ stops: [(x: Int, y: Int, wait: Double, facing: CharacterSprite.Facing?)]) -> Double {
		stops.indices.reduce(0) { total, i in
			let a = stops[i], b = stops[(i + 1) % stops.count]
			return total + a.wait + Double(abs(b.x - a.x) + abs(b.y - a.y)) / speed
		}
	}

	/// The ball, mid-rally: across the table and back, a little hop at each bounce.
	static func ball(_ r: Room, at t: TimeInterval) -> (x: Int, y: Int) {
		let tb = table(r)
		let phase = (t / rally).truncatingRemainder(dividingBy: 1)
		let across = phase < 0.5 ? phase * 2 : (1 - phase) * 2
		let x = tb.x + 3 + Int(across * Double(tb.w - 8))
		let hop = Int(4 * sin(across * .pi * 2).magnitude)
		return (x, tb.y + 3 - hop)
	}
}
