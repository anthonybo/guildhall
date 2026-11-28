import CoreGraphics
import Foundation

/// What one desk shows for its session: where the worker is, whether the screen is on,
/// and the marks around it. The office's rules (`office.ts`), cut down to a room where
/// nobody walks anywhere.
struct DeskLook: Equatable, Sendable {
	enum Place: Equatable, Sendable {
		/// In the chair, back to you, facing the screen: the browser's working pose.
		case seated
		/// Up and beside the desk, facing you: everyone the room has let go of the desk.
		case standing
	}

	enum Screen: Equatable, Sendable {
		case off
		/// On. `moving` when the code on it scrolls, which is only while it is working.
		case lit(moving: Bool)
	}

	var place: Place
	var screen: Screen
	var kind: OfficeArt.Kind
	var marker: CharacterLook.Marker?
	var unread: Bool
	/// Nil when there is no level to show (none yet, or 0).
	var level: Int?
	var worker: CharacterLook
	/// The harness, which decides monitor or laptop.
	var agent: String?

	init(_ session: Session) {
		var worker = CharacterLook(session)
		switch session.state {
		case .working, .shell:
			// Seated facing the screen, as the office sits whoever is at work.
			place = .seated
			worker.facing = .up
			screen = .lit(moving: true)
		case .needs, .error:
			// Turned round to you, the screen still showing what it is waiting on: the
			// browser's desk screens count a session that needs you as live.
			place = .standing
			screen = .lit(moving: false)
		case .review, .done, .parked, .unknown:
			// Done: the screen goes dark, as the room's does once its owner gets up.
			place = .standing
			screen = .off
		}
		self.worker = worker
		kind = OfficeArt.Kind(session.toolKind)
		marker = worker.marker
		unread = session.unread == true
		level = session.level.flatMap { $0 > 0 ? $0 : nil }
		agent = session.agent
	}

	/// A stable small number from the id, so two screens do not show the same code.
	static func seed(_ id: String) -> Int { Int(CharacterLook.stableHash(id) % 8) }
}

/// The order desks sit in: the list's own sections, so the office and the list never
/// disagree about who comes first.
enum OfficeOrder {
	static func sections(_ sessions: [Session]) -> [SessionSection] {
		SessionSection.make(sessions)
	}

	/// The project a desk's carpet and nameplate are colored by: the browser's `proj`.
	static func project(_ session: Session) -> String {
		session.proj ?? session.name ?? ""
	}

	static func colors(_ sessions: [Session]) -> [String: OfficeArt.RGB] {
		OfficeArt.projectColors(sessions.map(project))
	}
}
