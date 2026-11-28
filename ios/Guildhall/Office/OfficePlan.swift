import Foundation

/// Where everything in the office goes, in sprite pixels: a pure function of the room's
/// width and the sessions, so it can be tested without drawing anything.
///
/// The room reads top to bottom as the day does. Under the windows, whoever is working
/// sits at a desk, back to you, facing the screen. Through a door, the break room holds
/// the finished and the idle. Through the last door is YOUR office: anyone who needs you
/// has walked down and queued at your desk with their question in a bubble, which is the
/// one thing the phone is for (PRODUCT.md), so it is the one thing drawn in full
/// sentences. Chosen from three mocks by the person who uses it.
struct OfficePlan: Equatable, Sendable {
	enum Pose: Equatable, Sendable {
		/// At a desk facing the screen, typing or reading as the session's tool says.
		case seated
		/// Standing, facing you.
		case standing
	}

	struct Person: Equatable, Sendable {
		let id: String
		/// The sprite's top-left corner.
		let x: Int
		let y: Int
		let pose: Pose
	}

	struct Desk: Equatable, Sendable {
		let x: Int
		let y: Int
		/// Whose desk it is; nil for an empty one.
		let id: String?
	}

	/// Text over the room. Everything else is painted.
	struct Label: Equatable, Sendable {
		enum Kind: Equatable, Sendable { case plate, caption, speech, sign }
		let kind: Kind
		let text: String
		let x: Int
		let y: Int
		let w: Int
		/// The session it belongs to, for its color; nil for the room's own signs.
		var id: String?
		var lines = 1
	}

	/// A tap target: opens the session, as a row of the list does.
	struct Hit: Equatable, Sendable {
		let id: String
		let x: Int, y: Int, w: Int, h: Int
	}

	enum Zone: Equatable, Sendable { case work, breakRoom, yours }

	let width: Int
	private(set) var height = 0
	private(set) var desks: [Desk] = []
	private(set) var people: [Person] = []
	private(set) var labels: [Label] = []
	private(set) var hits: [Hit] = []
	/// Where each zone's floor starts, top to bottom; the walls between are drawn at these.
	private(set) var zones: [(zone: Zone, top: Int)] = []
	/// Your desk's top-left corner.
	private(set) var yourDesk = (x: 0, y: 0)
	/// The break room's floor and who is in it, in the list's order.
	private(set) var lounge = OfficeLife.Room(top: 0, width: 0, height: 0)
	private(set) var loungers: [String] = []

	static func == (a: Self, b: Self) -> Bool {
		a.width == b.width && a.height == b.height && a.desks == b.desks && a.people == b.people && a.labels == b.labels
			&& a.hits == b.hits && a.zones.map(\.top) == b.zones.map(\.top) && a.lounge == b.lounge && a.loungers == b.loungers
	}

	// Measured off the mocks at two points a pixel on a 393-point iPhone (176 pixels).
	static let wall = 38
	static let deskWidth = 32
	/// A desk, its worker, the nameplate and two lines of what they are doing.
	static let deskRow = 74
	/// The water cooler and coffee machine at the right of the break room's first row.
	static let kitchen = 52
	static let queueSlot = (w: 56, h: 72)
	static let door = 28
	static let divider = 10

	init(width: Int, sessions: [Session]) {
		self.width = width
		let o = OfficeOrder.sections(sessions)
		func group(_ g: SessionGroup) -> [Session] { o.first { $0.group == g }?.sessions ?? [] }
		layWork(group(.working))
		layBreakRoom(group(.finished) + group(.idle))
		layYours(group(.needsYou))
	}

	/// Desks across the room, as many rows as the workers need; one row of empty desks
	/// when nobody is working, because an office with no desks is not an office.
	private mutating func layWork(_ working: [Session]) {
		let top = Self.wall
		zones.append((.work, top))
		let across = max(1, (width - 8) / Self.deskWidth)
		let rows = max(1, (working.count + across - 1) / across)
		let x0 = (width - across * Self.deskWidth) / 2
		for i in 0..<(rows * across) {
			let x = x0 + (i % across) * Self.deskWidth, y = top + 6 + (i / across) * Self.deskRow
			guard i < working.count else {
				desks.append(Desk(x: x, y: y, id: nil))
				continue
			}
			let s = working[i]
			desks.append(Desk(x: x, y: y, id: s.id))
			people.append(Person(id: s.id, x: x + 2, y: y + 10, pose: .seated))
			labels.append(Label(kind: .plate, text: s.displayName, x: x + 1, y: y + 46, w: Self.deskWidth - 2, id: s.id))
			labels.append(Label(kind: .caption, text: s.activity ?? "", x: x - 2, y: y + 55, w: Self.deskWidth + 4, id: s.id, lines: 2))
			hits.append(Hit(id: s.id, x: x, y: y, w: Self.deskWidth, h: Self.deskRow - 2))
		}
		height = top + 6 + rows * Self.deskRow
	}

	/// The break room is a room, not a row of places: who stands where comes from
	/// `OfficeLife` moment by moment, so the plan keeps only who is in it.
	private mutating func layBreakRoom(_ resting: [Session]) {
		let top = height + Self.divider
		zones.append((.breakRoom, top))
		lounge = OfficeLife.Room(top: top, width: width, height: OfficeLife.depth)
		loungers = resting.map(\.id)
		height = top + OfficeLife.depth
	}

	/// Your office: the queue, then your desk. With nobody waiting the room still has your
	/// desk in it, and a line saying so.
	private mutating func layYours(_ needs: [Session]) {
		let top = height + Self.divider
		zones.append((.yours, top))
		let across = max(1, width / Self.queueSlot.w)
		let rows = (needs.count + across - 1) / across
		for (i, s) in needs.enumerated() {
			let inRow = min(across, needs.count - (i / across) * across)
			let x0 = (width - inRow * Self.queueSlot.w) / 2
			let x = x0 + (i % across) * Self.queueSlot.w, y = top + 4 + (i / across) * Self.queueSlot.h
			labels.append(Label(kind: .speech, text: s.activity ?? s.waitingFor ?? "Needs you", x: x + 1, y: y, w: Self.queueSlot.w - 2, id: s.id, lines: 2))
			people.append(Person(id: s.id, x: x + 20, y: y + 26, pose: .standing))
			labels.append(Label(kind: .plate, text: s.displayName, x: x + 4, y: y + 58, w: Self.queueSlot.w - 8, id: s.id))
			hits.append(Hit(id: s.id, x: x, y: y, w: Self.queueSlot.w, h: Self.queueSlot.h - 2))
		}
		var y = top + 4 + rows * Self.queueSlot.h
		if needs.isEmpty {
			labels.append(Label(kind: .caption, text: "Nobody needs you", x: 0, y: y + 6, w: width))
			y += 22
		}
		yourDesk = ((width - 80) / 2, y + 8)
		labels.append(Label(kind: .sign, text: "YOUR DESK", x: 0, y: y + 26, w: width))
		height = y + 40
	}
}
