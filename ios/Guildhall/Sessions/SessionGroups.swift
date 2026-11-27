import SwiftUI

/// The list's sections, in the order they are shown: whatever needs the person
/// first, because that is the reason to open the app.
enum SessionGroup: Int, CaseIterable, Sendable, Comparable {
	case needsYou
	case working
	case finished
	case idle

	init(_ state: SessionState) {
		switch state {
		case .error, .needs: self = .needsYou
		case .working, .shell: self = .working
		case .review, .done: self = .finished
		case .parked, .unknown: self = .idle
		}
	}

	var title: String {
		switch self {
		case .needsYou: "Needs you"
		case .working: "Working"
		case .finished: "Finished"
		case .idle: "Idle"
		}
	}

	static func < (a: SessionGroup, b: SessionGroup) -> Bool { a.rawValue < b.rawValue }
}

struct SessionSection: Identifiable, Equatable, Sendable {
	let group: SessionGroup
	let sessions: [Session]
	var id: SessionGroup { group }

	/// Sessions in sections, empty sections left out.
	///
	/// Within a section: the server's urgency order first (an error above a question),
	/// then the most recently active, then by name and id so rows do not swap places
	/// between two snapshots that tie.
	static func make(_ sessions: [Session]) -> [SessionSection] {
		let sorted = sessions.sorted { a, b in
			if a.state.rank != b.state.rank { return a.state.rank < b.state.rank }
			let sa = a.stale ?? .infinity
			let sb = b.stale ?? .infinity
			if sa != sb { return sa < sb }
			if a.displayName != b.displayName { return a.displayName < b.displayName }
			return a.id < b.id
		}
		let grouped = Dictionary(grouping: sorted) { SessionGroup($0.state) }
		return SessionGroup.allCases.compactMap { group in
			guard let rows = grouped[group], !rows.isEmpty else { return nil }
			return SessionSection(group: group, sessions: rows)
		}
	}
}

/// How each state looks: a color and a symbol, never color alone, and words for
/// VoiceOver. System colors, so each adapts to dark mode on its own.
struct StateStyle: Sendable {
	let label: String
	let symbol: String
	let color: Color

	init(_ state: SessionState) {
		switch state {
		case .error: (label, symbol, color) = ("Error", "exclamationmark.octagon.fill", .red)
		case .needs: (label, symbol, color) = ("Needs you", "hand.raised.fill", .orange)
		case .working: (label, symbol, color) = ("Working", "gearshape.2.fill", .blue)
		case .shell: (label, symbol, color) = ("Running a command", "terminal.fill", .teal)
		case .review: (label, symbol, color) = ("Ready to review", "eye.fill", .purple)
		case .done: (label, symbol, color) = ("Done", "checkmark.circle.fill", .green)
		case .parked: (label, symbol, color) = ("Idle", "moon.zzz.fill", .gray)
		case .unknown(let raw): (label, symbol, color) = (raw.isEmpty ? "Unknown" : raw.capitalized, "questionmark.circle", .gray)
		}
	}
}

enum Age {
	/// How long ago a session was last active: its `stale` (ms, as of the snapshot)
	/// plus the time since the snapshot arrived, because the feed can sit 30 s
	/// between pushes and the ages would freeze otherwise (API.md §2).
	static func seconds(stale: Double?, receivedAt: Date?, now: Date) -> TimeInterval? {
		guard let stale, stale >= 0 else { return nil }
		let since = receivedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
		return stale / 1000 + since
	}

	/// "now", "4m", "3h", "2d": short enough for the trailing edge of a row.
	static func short(_ seconds: TimeInterval) -> String {
		switch seconds {
		case ..<60: "now"
		case ..<3600: "\(Int(seconds / 60))m"
		case ..<86400: "\(Int(seconds / 3600))h"
		default: "\(Int(seconds / 86400))d"
		}
	}

	/// The same in words, for VoiceOver.
	static func spoken(_ seconds: TimeInterval) -> String {
		func unit(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s") ago" }
		switch seconds {
		case ..<60: return "just now"
		case ..<3600: return unit(Int(seconds / 60), "minute")
		case ..<86400: return unit(Int(seconds / 3600), "hour")
		default: return unit(Int(seconds / 86400), "day")
		}
	}
}
