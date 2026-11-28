import Foundation
import Testing
import UIKit

@testable import Guildhall

/// The phone draws the same worker the office draws: same frame, same mirror, same hue.
///
/// Expected values come from running `frameOf` in src/characters.ts with node over the
/// same PNGs (palette, hueShift, facing, pose, step, and the level whose tier color is
/// pinned on). `opaque` counts drawn pixels; `sum` is Σ(3r + 5g + 7b) over them, so any
/// pixel cut, flipped or colored differently changes it.
@MainActor
struct CharacterSpriteTests {
	struct Case {
		let palette: Int, hueShift: Double, facing: CharacterSprite.Facing, pose: CharacterSprite.Pose
		let step: Int, level: Int?
		let opaque: Int, sum: Int
		/// (x, y, rgb or nil) at a few spots, so a failure says where.
		let pixels: [(Int, Int, CharacterSprite.RGB?)]
	}

	static func rgb(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> CharacterSprite.RGB { .init(r: r, g: g, b: b) }

	static let cases: [Case] = [
		Case(palette: 0, hueShift: 0, facing: .down, pose: .typing, step: 0, level: nil, opaque: 294, sum: 352_927,
		     pixels: [(3, 11, rgb(177, 134, 73)), (6, 22, rgb(255, 255, 255)), (10, 23, rgb(17, 73, 120)), (0, 0, nil)]),
		Case(palette: 1, hueShift: 55, facing: .down, pose: .walk, step: 1, level: nil, opaque: 354, sum: 376_347,
		     pixels: [(3, 11, rgb(113, 144, 45)), (7, 12, rgb(169, 214, 125)), (2, 21, rgb(145, 155, 86))]),
		Case(palette: 4, hueShift: 110, facing: .left, pose: .reading, step: 1, level: nil, opaque: 242, sum: 240_251,
		     pixels: [(3, 11, rgb(18, 72, 42)), (7, 12, rgb(14, 52, 25)), (10, 23, rgb(76, 76, 76)), (15, 14, nil)]),
		Case(palette: 2, hueShift: 165, facing: .right, pose: .typing, step: 1, level: 12, opaque: 249, sum: 195_780,
		     pixels: [(3, 11, rgb(33, 38, 38)), (11, 13, rgb(41, 78, 84)), (6, 22, rgb(12, 163, 213)), (2, 21, nil)]),
		Case(palette: 3, hueShift: 0, facing: .down, pose: .walk, step: 1, level: 30, opaque: 311, sum: 690_846,
		     pixels: [(3, 11, rgb(176, 166, 163)), (7, 12, rgb(182, 115, 82)), (6, 22, rgb(189, 189, 189))]),
	]

	@Test func framesMatchTheOffice() throws {
		let sheets = CharacterImages.loadSheets()
		try #require(sheets.count == 6, "the six sheets ship in the asset catalog")
		for c in Self.cases {
			let badge = c.level.map { CharacterSprite.tierColor(level: $0) }
			let g = try #require(CharacterSprite.frame(sheets: sheets, palette: c.palette, hueShift: c.hueShift,
			                                           facing: c.facing, pose: c.pose, step: c.step, badge: badge))
			let drawn = g.pixels.compactMap { $0 }
			let sum = drawn.reduce(0) { $0 + Int($1.r) * 3 + Int($1.g) * 5 + Int($1.b) * 7 }
			let label = "palette \(c.palette) hue \(c.hueShift) \(c.facing) \(c.pose)"
			#expect(drawn.count == c.opaque, "\(label): opaque pixels")
			#expect(sum == c.sum, "\(label): color checksum")
			for (x, y, want) in c.pixels {
				#expect(g[x, y] == want, "\(label) at (\(x), \(y))")
			}
		}
	}

	/// Left is right mirrored, column for column, before anything else is done to it.
	@Test func leftIsRightMirrored() throws {
		let sheets = CharacterImages.loadSheets()
		let right = try #require(CharacterSprite.frame(sheets: sheets, palette: 2, hueShift: 55, facing: .right, pose: .walk, step: 0, badge: nil))
		let left = try #require(CharacterSprite.frame(sheets: sheets, palette: 2, hueShift: 55, facing: .left, pose: .walk, step: 0, badge: nil))
		for y in 0..<CharacterSprite.frameHeight {
			for x in 0..<CharacterSprite.frameWidth {
				#expect(left[x, y] == right[CharacterSprite.frameWidth - 1 - x, y])
			}
		}
	}

	/// The crop keeps the head in place when a worker sits down: the first drawn row is
	/// the same in the standing and the typing image.
	@Test func cropKeepsTheHeadStill() throws {
		let sheets = CharacterImages.loadSheets()
		func firstRow(_ pose: CharacterSprite.Pose, step: Int) throws -> Int {
			let g = try #require(CharacterSprite.frame(sheets: sheets, palette: 0, hueShift: 0, facing: .down, pose: pose, step: step, badge: nil))
			let top = CharacterSprite.cropTop(pose)
			return try #require((top..<g.height).first { y in (0..<g.width).contains { g[$0, y] != nil } }) - top
		}
		#expect(try firstRow(.walk, step: 1) == 1)
		#expect(try firstRow(.typing, step: 0) == 1)
		#expect(try firstRow(.reading, step: 0) == 1)
		let standing = try #require(CharacterSprite.frame(sheets: sheets, palette: 0, hueShift: 0, facing: .down, pose: .walk, step: 1, badge: nil))
		let image = try #require(CharacterSprite.image(standing, top: 2, rows: 24))
		#expect(image.width == 16 && image.height == 24)
	}

	@Test func tierColorsFollowTheLadder() {
		#expect(CharacterSprite.tierColor(level: 1) == Self.rgb(150, 158, 185))
		#expect(CharacterSprite.tierColor(level: 4) == Self.rgb(150, 158, 185))
		#expect(CharacterSprite.tierColor(level: 11) == Self.rgb(110, 200, 240))
		#expect(CharacterSprite.tierColor(level: 99) == Self.rgb(255, 225, 130))
	}
}

/// Which pose each state and tool gets.
struct CharacterLookTests {
	func look(_ state: String, tool: String? = nil) -> CharacterLook {
		var s = Session(id: "00000000-0000-4000-8000-000000000001")
		s.stateRaw = state
		s.toolKind = tool
		s.palette = 4
		s.hueShift = 55
		return CharacterLook(s)
	}

	@Test func workingTypesOrReads() {
		#expect(look("working", tool: "edit").pose == .typing)
		#expect(look("working", tool: "run").pose == .typing)
		#expect(look("shell", tool: "run").pose == .typing)
		#expect(look("working", tool: "read").pose == .reading)
		#expect(look("working", tool: "search").pose == .reading)
		#expect(look("working").animated)
		#expect(look("working").marker == nil)
	}

	@Test func needsYouStandsWithAMarker() {
		let needs = look("needs", tool: "edit")
		#expect(needs.pose == .walk && needs.restingStep == 1 && !needs.animated)
		#expect(needs.marker == .needsYou)
		#expect(look("error").marker == .error)
	}

	@Test func finishedStandsStillAndIdleRecedes() {
		for state in ["done", "review"] {
			let l = look(state, tool: "edit")
			#expect(l.pose == .walk && !l.animated && !l.receded && l.marker == nil)
		}
		#expect(look("parked").receded)
		#expect(look("something-new").receded)
	}

	@Test func everyoneFacesTheViewer() {
		for state in ["working", "needs", "done", "parked"] {
			#expect(look(state).facing == .down)
			#expect(look(state).palette == 4 && look(state).hueShift == 55)
		}
	}

	/// Two frames, alternating every 0.3 s; a still worker always shows its resting frame.
	@Test func stepsAtTheOfficeBeat() {
		let working = look("working")
		let t = Date(timeIntervalSinceReferenceDate: 3000)
		let a = working.step(at: t, id: "x")
		#expect(working.step(at: t + 0.3, id: "x") == a + 1)
		#expect(look("done").step(at: t, id: "x") == 1)
		#expect(look("done").step(at: t + 0.3, id: "x") == 1)
	}

	/// A closed session has no look from the server, so it gets one from its id: the same
	/// one every time, a still standing worker, inside the office's palette and hue steps,
	/// and different sessions do not all collapse onto one worker.
	@Test func closedSessionsWearAStableLookFromTheirId() {
		let ids = (0..<40).map { "00000000-0000-4000-8000-0000000000\(String(format: "%02d", $0))" }
		let looks = ids.map { CharacterLook(closed: $0) }
		#expect(looks == ids.map { CharacterLook(closed: $0) })
		for l in looks {
			#expect((0..<CharacterSprite.sheetCount).contains(l.palette))
			#expect([0, 55, 110].contains(l.hueShift))
			#expect(l.pose == .walk && !l.animated && l.restingStep == 1)
			#expect(l.marker == nil && l.badge == nil && !l.receded && l.facing == .down)
		}
		#expect(Set(looks.map(\.palette)).count == CharacterSprite.sheetCount)
		#expect(Set(looks.map(\.hueShift)).count > 1)
		// Pinned, so a change to the hash (which would re-dress every closed session) is a
		// decision rather than an accident: FNV-1a of "a" is 0xE40C292C.
		#expect(CharacterLook.stableHash("a") == 0xE40C_292C)
	}

	@Test func decodesTheLook() throws {
		let data = Data(#"{"sessions":[{"id":"a","palette":5,"hueShift":110,"level":12,"xp":"oops"}]}"#.utf8)
		let s = try #require(try SessionsSnapshot.decode(data).sessions.first)
		#expect(s.palette == 5 && s.hueShift == 110 && s.level == 12)
		#expect(s.xp == nil)
	}
}
