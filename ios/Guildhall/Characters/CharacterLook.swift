import Foundation

/// What a session's worker is doing on the home screen, from its state and current tool.
///
/// The office sits a working session at its desk typing and stands everyone else up,
/// facing wherever they wandered (`office.ts`, `pose = seated ? 'typing' : 'walk'`). A
/// row has no room to wander, so every worker faces the person holding the phone, and
/// the pose carries the rest:
///
/// - working or running a command: typing, or reading (the sheets' glasses-and-paper
///   frames, which the sheets carry and the office's desks do not use) while the tool
///   is a read or a search;
/// - waiting on you, or stopped by an error: standing, with a raised "!" beside them,
///   the phone's version of the office's "needs you" placard;
/// - finished or idle: standing still, idle ones a step back from the rest.
struct CharacterLook: Equatable, Sendable {
	enum Marker: Equatable, Sendable {
		case needsYou
		case error
	}

	var palette: Int
	var hueShift: Double
	var facing: CharacterSprite.Facing
	var pose: CharacterSprite.Pose
	/// Whether the pose cycles. Only working sessions move: a list where everybody
	/// fidgets says nothing about who is busy.
	var animated: Bool
	/// The still frame: the cycle's step a standing worker holds (the office's idle `1`).
	var restingStep: Int
	var marker: Marker?
	/// Idle for a while: drawn quieter, so the eye skips it.
	var receded: Bool
	/// The level's tier color pinned to the shirt, as the office does, when it has one.
	var badge: CharacterSprite.RGB?

	init(_ session: Session) {
		palette = session.palette ?? 0
		hueShift = session.hueShift ?? 0
		facing = .down
		badge = session.level.map { CharacterSprite.tierColor(level: $0) }
		marker = nil
		receded = false
		switch session.state {
		case .working, .shell:
			pose = Self.readsRatherThanTypes(session.toolKind) ? .reading : .typing
			animated = true
			restingStep = 0
		case .needs:
			(pose, animated, restingStep, marker) = (.walk, false, 1, .needsYou)
		case .error:
			(pose, animated, restingStep, marker) = (.walk, false, 1, .error)
		case .review, .done:
			(pose, animated, restingStep) = (.walk, false, 1)
		case .parked, .unknown:
			(pose, animated, restingStep, receded) = (.walk, false, 1, true)
		}
	}

	/// A worker who is not a live session (the empty list, a closed session): standing
	/// still and facing out, with no marker, badge or fade.
	init(standing palette: Int, hueShift: Double = 0) {
		self.palette = palette
		self.hueShift = hueShift
		facing = .down
		pose = .walk
		animated = false
		restingStep = 1
		marker = nil
		receded = false
		badge = nil
	}

	/// The look for a closed session, which the server does not send: `/api/closed` reads
	/// transcripts, and the office's `assignLooks` hands looks out by position among the
	/// LIVE sessions, so a closed one never kept one to send. Derived from the id instead,
	/// on the same scheme (sheets first, then the next 55-degree hue step), over the first
	/// three hue steps, so the same closed session wears the same worker on every visit.
	/// It is not the look it had in the office, which was only ever its seat that day.
	init(closed id: String) {
		let slot = Self.stableHash(id) % UInt32(CharacterSprite.sheetCount * 3)
		let n = UInt32(CharacterSprite.sheetCount)
		self.init(standing: Int(slot % n), hueShift: Double(slot / n) * 55)
	}

	/// FNV-1a over the id's UTF-8: `hashValue` is seeded per launch, and a look that changed
	/// every launch would be no look at all.
	static func stableHash(_ id: String) -> UInt32 {
		id.utf8.reduce(2_166_136_261 as UInt32) { ($0 ^ UInt32($1)) &* 16_777_619 }
	}

	/// `toolKind` is the broad class of the current tool (`src/data/types.ts`): reading a
	/// file and searching for one are both looking things up.
	static func readsRatherThanTypes(_ toolKind: String?) -> Bool {
		toolKind == "read" || toolKind == "search"
	}

	/// The office's typing beat: one frame every `TYPE_FRAME_SEC` (0.3 s, office/model.ts).
	static let frameSeconds: TimeInterval = 0.3

	/// Whole `seconds` since the clock's start at `date`. A tick lands ON a boundary, and
	/// the schedule adds its period over and over, so its dates drift just below one:
	/// read off `entries`, 815000000.7 / 0.3 came out 2716666667.9999995. Floored bare,
	/// that frame was drawn twice and the next skipped (`SpriteClockTests`). A hundredth
	/// of a period (3 ms) of slack covers the drift and is invisible anywhere else.
	static func ticks(_ date: Date, every seconds: TimeInterval) -> Int {
		Int((date.timeIntervalSinceReferenceDate / seconds + 0.01).rounded(.down))
	}

	/// Which step of the cycle to draw at `date`.
	///
	/// Each session is offset by a stable amount from its id, so a screen of workers does
	/// not type in lockstep; the office gets the same variety from when each sat down.
	func step(at date: Date, id: String) -> Int {
		guard animated else { return restingStep }
		return Self.ticks(date, every: Self.frameSeconds) &+ Self.phase(id)
	}

	/// A small stable number from the id; `hashValue` is seeded per launch.
	static func phase(_ id: String) -> Int {
		id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % 7
	}
}
