import CoreGraphics
import Foundation
import os

/// Paints everything in the office that holds still into ONE image: floors, walls,
/// furniture, desks and their screens, and everyone not at work. Redrawn only when what it
/// shows changes, never on a clock. Only the workers typing at their desks move, and the
/// screen draws them over this (`OfficeView`).
///
/// One picture rather than a view per desk: the card grid it replaces kept a view tree
/// and a clock per desk, and the phone measured 8.1 redraws a second with ten desks.
@MainActor
enum OfficePaint {
	private static var last: (key: String, image: CGImage?)?

	/// Painting the room is the office's one costly step, so each repaint is timed and
	/// logged where Console and Instruments see it (subsystem `dev.guildhall.app`,
	/// category `perf`, an "office paint" signpost). Over a frame's worth is a notice: a
	/// regression shows up in the phone's own log, not only in a test.
	private static let log = Logger(subsystem: "dev.guildhall.app", category: "perf")
	private static let signposts = OSSignposter(logger: log)
	/// One frame at 60 Hz. A Release build measured 7.2 cpu-ms for nine sessions in the
	/// simulator on a loaded Intel Mac (`OfficePerfTests`).
	static let budgetMS = 16.0

	/// The room's picture, from the cache when nothing in it changed.
	static func image(_ plan: OfficePlan, _ sessions: [Session]) -> CGImage? {
		let key = signature(plan, sessions)
		if let last, last.key == key { return last.image }
		let state = signposts.beginInterval("office paint")
		var start = timespec(), end = timespec()
		clock_gettime(CLOCK_THREAD_CPUTIME_ID, &start)
		let image = CharacterSprite.image(paint(plan, sessions), top: 0, rows: plan.height)
		clock_gettime(CLOCK_THREAD_CPUTIME_ID, &end)
		signposts.endInterval("office paint", state)
		let ms = Double(end.tv_sec - start.tv_sec) * 1000 + Double(end.tv_nsec - start.tv_nsec) / 1_000_000
		if ms > budgetMS {
			log.notice("office paint took \(ms, format: .fixed(precision: 1)) cpu-ms, over its \(budgetMS, format: .fixed(precision: 0)) ms budget (\(sessions.count) sessions)")
		} else {
			log.debug("office paint \(ms, format: .fixed(precision: 2)) cpu-ms (\(sessions.count) sessions)")
		}
		last = (key, image)
		return image
	}

	/// Everything the picture depends on, as text: the plan and, per session, what its
	/// desk and person show.
	static func signature(_ plan: OfficePlan, _ sessions: [Session]) -> String {
		var parts = ["\(plan.width)x\(plan.height)", "\(plan.desks)", "\(plan.people)"]
		for s in sessions {
			parts.append([s.id, s.stateRaw ?? "", s.toolKind ?? "", s.agent ?? "", "\(s.level ?? 0)", "\(s.unread == true)",
			              "\(s.palette ?? -1)", "\(s.hueShift ?? 0)"].joined(separator: ","))
		}
		return parts.joined(separator: "|")
	}

	static func paint(_ plan: OfficePlan, _ sessions: [Session]) -> CharacterSprite.Grid {
		let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
		var p = OfficeArt.Pixels(plan.width, plan.height)
		let w = plan.width
		let tops = Dictionary(plan.zones.map { ($0.zone, $0.top) }, uniquingKeysWith: { a, _ in a })
		let breakTop = tops[.breakRoom] ?? plan.height, yoursTop = tops[.yours] ?? plan.height

		// Floors first, each from its wall down, so a doorway shows the room beyond it.
		p.checker(0, 0, w, breakTop - OfficePlan.divider, OfficeArt.floor, OfficeArt.floorAlt)
		p.planks(0, breakTop - OfficePlan.divider, w, yoursTop - breakTop)
		p.checker(0, yoursTop - OfficePlan.divider, w, plan.height - yoursTop + OfficePlan.divider,
		          OfficeArt.Furniture.carpet, OfficeArt.Furniture.carpetAlt)
		wall(&p, w)
		p.divider(breakTop - OfficePlan.divider, width: w, doorX: w - OfficePlan.door - 20, doorW: OfficePlan.door)
		p.divider(yoursTop - OfficePlan.divider, width: w, doorX: (w - OfficePlan.door) / 2, doorW: OfficePlan.door)

		for desk in plan.desks {
			p.desk(desk.x, desk.y)
			guard let id = desk.id, let s = byID[id] else {
				p.blit(OfficeArt.monitor(lit: false, frame: 0, seed: 0, kind: .think, agent: nil), desk.x + 2, desk.y)
				continue
			}
			let look = DeskLook(s)
			p.blit(OfficeArt.monitor(lit: look.screen != .off, frame: 2, seed: DeskLook.seed(s.id), kind: look.kind, agent: look.agent),
			       desk.x + 2, desk.y)
			if let level = look.level { p.blit(OfficeArt.badge(level: min(99, level)), desk.x + 18, desk.y + 6) }
			if look.unread { p.blit(OfficeArt.note(), desk.x + 13, desk.y + 2) }
		}

		// The break room's furniture (`OfficeLife` puts people at it): the couch, the water
		// and the coffee along the top, the ping-pong table below.
		p.couch(8, breakTop + 10, 64)
		p.cooler(w - OfficePlan.kitchen + 6, breakTop + 2)
		p.coffee(w - OfficePlan.kitchen + 20, breakTop + 2)
		let table = OfficeLife.table(plan.lounge)
		p.pingPong(table.x, table.y, table.w, table.h)

		// Your desk: wider than anyone's, your screen on.
		let you = plan.yourDesk
		p.desk(you.x, you.y - 12, w: 80, chair: false)
		p.blit(OfficeArt.monitor(lit: true, frame: 1, seed: 3, kind: .edit, agent: nil), you.x + 32, you.y - 12)
		p.blit(OfficeArt.plant(), 2, plan.height - 18)
		p.blit(OfficeArt.plant(), w - 18, plan.height - 18)

		for person in plan.people where person.pose == .standing {
			guard let s = byID[person.id] else { continue }
			let look = CharacterLook(s)
			let grid = CharacterSprite.frame(sheets: CharacterImages.loadSheets(), palette: look.palette, hueShift: look.hueShift,
			                                 facing: .down, pose: .walk, step: 1, badge: look.badge)
			p.blit(SessionGroup(s.state) == .idle ? grid.map(dim) : grid, person.x, person.y)
			if let marker = look.marker {
				p.blit(OfficeArt.bubble(marker == .error ? OfficeArt.errorColor : OfficeArt.needsColor), person.x - 12, person.y - 2)
			}
			if s.unread == true { p.blit(OfficeArt.note(), person.x + 13, person.y - 2) }
		}
		return p.grid
	}

	/// The back wall and what hangs on it, the right-hand things kept to the right edge
	/// so a wider room spreads them out rather than leaving a gap.
	private static func wall(_ p: inout OfficeArt.Pixels, _ w: Int) {
		let h = OfficePlan.wall
		p.backWall(w, h)
		p.window(6, 6, 34, h - 14)
		if w >= 150 { p.window(46, 6, 34, h - 14) }
		if w >= 176 { p.blit(OfficeArt.whiteboard(), 90, 6) }
		p.clock(w - 48, 8)
		p.blit(OfficeArt.shelf(), w - 32, h - 18)
		p.blit(OfficeArt.plant(), w - 16, h - 18)
	}

	/// Idle: further away, as the list fades them.
	private static func dim(_ g: CharacterSprite.Grid) -> CharacterSprite.Grid {
		var g = g
		g.pixels = g.pixels.map { c in
			c.map { CharacterSprite.RGB(r: UInt8(Int($0.r) * 6 / 10), g: UInt8(Int($0.g) * 6 / 10), b: UInt8(Int($0.b) * 7 / 10)) }
		}
		return g
	}
}
