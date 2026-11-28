import CoreGraphics
import Foundation
import Testing

@testable import Guildhall

/// The office on the phone draws the browser's furniture and follows its rules.
///
/// Art expectations come from running `monitor`, `badge` and `prop` in src/ with node.
/// `sum` weights Σ(3r + 5g + 7b) by a position factor, so a pixel moved, missing or
/// recolored changes it, not only a color count.
struct OfficeArtTests {
	static func signature(_ g: CharacterSprite.Grid) -> (opaque: Int, sum: Int) {
		var opaque = 0, sum = 0
		for y in 0..<g.height {
			for x in 0..<g.width {
				guard let c = g[x, y] else { continue }
				opaque += 1
				sum += (Int(c.r) * 3 + Int(c.g) * 5 + Int(c.b) * 7) * (1 + ((x * 7 + y * 13) % 11))
			}
		}
		return (opaque, sum)
	}

	@Test(arguments: [
		(true, 0, 0, OfficeArt.Kind.edit, nil as String?, 294, 2_257_752),
		(true, 3, 5, .read, nil, 294, 2_290_617),
		(false, 0, 2, .think, nil, 294, 1_691_394),
		(true, 1, 7, .run, "codex", 284, 2_317_166),
		(false, 0, 0, .search, "codex", 284, 1_817_336),
		(true, 2, 4, .agent, nil, 294, 2_263_747),
	])
	func monitorsMatchTheBrowser(lit: Bool, frame: Int, seed: Int, kind: OfficeArt.Kind, agent: String?, opaque: Int, sum: Int) {
		let g = OfficeArt.monitor(lit: lit, frame: frame, seed: seed, kind: kind, agent: agent)
		#expect(g.width == 16 && g.height == 24)
		let got = Self.signature(g)
		#expect(got.opaque == opaque && got.sum == sum, "monitor \(lit) \(frame) \(seed) \(kind) \(agent ?? "-"): \(got)")
	}

	@Test(arguments: [(1, 2_446_924), (7, 2_387_890), (12, 2_356_276), (30, 2_283_046), (99, 2_225_830)])
	func badgesMatchTheBrowser(level: Int, sum: Int) {
		let got = Self.signature(OfficeArt.badge(level: level))
		#expect(got.opaque == 160 && got.sum == sum, "level \(level): \(got)")
	}

	@Test func wallPropsMatchTheBrowser() {
		#expect(Self.signature(OfficeArt.whiteboard()) == (330, 6_444_482))
		#expect(Self.signature(OfficeArt.shelf()) == (196, 1_783_962))
		#expect(Self.signature(OfficeArt.plant()) == (91, 814_526))
	}

	/// The nameplates are dark ink on the project's color, and every color must hold body
	/// text at WCAG AA, in light mode and dark alike (the room does not change with them).
	@Test func nameplatesAreReadableOnEveryColor() {
		for c in OfficeArt.roofs {
			#expect(OfficeArt.contrast(OfficeArt.ink, c) >= 4.5, "ink on \(c)")
		}
		// And the floor's section labels.
		#expect(OfficeArt.contrast(OfficeArt.label, OfficeArt.floor) >= 4.5)
	}

	/// The browser's `projectColours`: by index over the sorted names, JavaScript's sort.
	@Test func projectsGetTheBrowsersColors() {
		let colors = OfficeArt.projectColors(["zeta", "alpha", "Beta", "alpha"])
		// "Beta" sorts before "alpha" by code unit, as JavaScript sorts it.
		#expect(colors["Beta"] == OfficeArt.roofs[0])
		#expect(colors["alpha"] == OfficeArt.roofs[1])
		#expect(colors["zeta"] == OfficeArt.roofs[2])
		let many = OfficeArt.projectColors((0..<13).map { String(format: "p%02d", $0) })
		#expect(many["p12"] == OfficeArt.roofs[0], "wraps after twelve")
	}
}

struct OfficeLayoutTests {
	static func session(_ state: String, tool: String? = nil, level: Int? = nil, unread: Bool? = nil, id: String = "a") -> Session {
		var s = Session(id: id)
		s.stateRaw = state
		s.toolKind = tool
		s.level = level
		s.unread = unread
		return s
	}

	/// Who sits, who stands, and which screens are on.
	@Test func poseDecidesTheScreen() {
		let typing = DeskLook(Self.session("working", tool: "edit"))
		#expect(typing.place == .seated && typing.screen == .lit(moving: true))
		#expect(typing.worker.pose == .typing && typing.worker.facing == .up, "back to you, facing the screen")
		#expect(typing.kind == .edit)

		let reading = DeskLook(Self.session("shell", tool: "read"))
		#expect(reading.place == .seated && reading.worker.pose == .reading && reading.kind == .read)

		for state in ["needs", "error"] {
			let asking = DeskLook(Self.session(state))
			#expect(asking.place == .standing && asking.screen == .lit(moving: false), "\(state)")
			#expect(asking.worker.facing == .down && asking.marker != nil && !asking.worker.animated, "\(state)")
		}
		#expect(DeskLook(Self.session("error")).marker == .error)

		for state in ["review", "done", "parked", "whatever"] {
			let away = DeskLook(Self.session(state))
			#expect(away.place == .standing && away.screen == .off && away.marker == nil, "\(state)")
		}
		#expect(DeskLook(Self.session("parked")).worker.receded)
		#expect(DeskLook(Self.session("working", tool: "telepathy")).kind == .think, "unknown tool")
	}

	@Test func marksFollowTheSession() {
		#expect(DeskLook(Self.session("done", level: 0)).level == nil, "no card for level 0")
		#expect(DeskLook(Self.session("done", level: 7)).level == 7)
		#expect(DeskLook(Self.session("done", unread: true)).unread)
		#expect(!DeskLook(Self.session("done")).unread)
	}

	/// Needs you first, then working, then the rest: the list's order.
	@Test func desksSitInTheListsOrder() {
		let sessions = [
			Self.session("parked", id: "1"), Self.session("working", id: "2"), Self.session("done", id: "3"),
			Self.session("needs", id: "4"), Self.session("error", id: "5"), Self.session("shell", id: "6"),
		]
		let order = OfficeOrder.sections(sessions).flatMap(\.sessions).map(\.id)
		#expect(order == ["5", "4", "2", "6", "3", "1"])
		#expect(OfficeOrder.sections(sessions).map(\.group) == [.needsYou, .working, .finished, .idle])
	}

	@Test func seedsAreStableAndSmall() {
		#expect(DeskLook.seed("abc") == DeskLook.seed("abc"))
		#expect((0..<8).contains(DeskLook.seed("00000000-0000-4000-8000-000000000001")))
	}
}
