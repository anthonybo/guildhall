import SwiftUI

/// How much room a session gets, by whose move it is.
///
/// What needs the person is the reason to open the app, so it gets a card of its own with
/// the worker drawn large; a working session is a full row with its worker at the desk; a
/// finished or idle one is a single compact line.
enum SessionRowSize: Sendable {
	case card
	case row
	case compact

	init(_ group: SessionGroup) {
		switch group {
		case .needsYou: self = .card
		case .working: self = .row
		case .finished, .idle: self = .compact
		}
	}

	/// Points per sprite pixel, before Dynamic Type. 3 on a card (48x72 pt) and 2 in a row
	/// (32x48): 3 in every row made a working row taller than its three lines of text and
	/// pushed the list off the screen, and 1 is a 16-point smudge.
	var spriteScale: Int { self == .card ? 3 : 2 }

	/// Head to knees on cards and rows; head and chest on a compact line, which has two
	/// lines of text beside it. Head and shoulders (16 rows) was tried first and read as a
	/// tuft of hair: at 2 pt a pixel the face is only six rows of it.
	var spriteRows: Int { self == .compact ? 20 : 24 }

	/// The width every row gives its worker, whatever its size, with the tile centered in
	/// it: the card's tile (48 pt of sprite and 4 pt each side). One width keeps the names
	/// in one column down the screen; per-size tiles put them at three different x
	/// positions (measured 238, 195 and 186 px in the row snapshot), and the unread dot
	/// pushed a fourth.
	static let slotWidth: CGFloat = 56

	/// Between the slot and the text, on every size, for the same reason.
	static let textGap: CGFloat = 12

	/// The card's side padding, which the rows share so their slots line up too.
	static let sidePadding: CGFloat = 14
}

/// One session, at the size its section gives it.
struct SessionRow: View {
	let session: Session
	let age: TimeInterval?
	var size: SessionRowSize = .row
	/// Whether the list is on screen and the app in front, so workers may move.
	var active = true

	@ScaledMetric(relativeTo: .body) private var slot = SessionRowSize.slotWidth

	var body: some View {
		let style = StateStyle(session.state)
		Group {
			switch size {
			case .card: card(style)
			case .row: row(style)
			case .compact: compact(style)
			}
		}
		.contentShape(Rectangle())
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(spoken(style))
		.accessibilityIdentifier("session-row")
	}

	// MARK: The three sizes

	private func card(_ style: StateStyle) -> some View {
		HStack(alignment: .top, spacing: SessionRowSize.textGap) {
			avatar(style)
			VStack(alignment: .leading, spacing: 4) {
				nameLine
				// What it is waiting for is the fact the card exists to carry, so it leads,
				// in primary text: the symbol beside it holds the state color, because
				// orange text on white is near 2:1.
				Label {
					Text(waiting(style))
						.font(.subheadline.weight(.semibold))
				} icon: {
					Image(systemName: style.symbol)
						.foregroundStyle(style.color)
				}
				.labelStyle(.titleAndIcon)
				if let title = shownTitle {
					Text(title)
						.font(.subheadline)
						.lineLimit(2)
				}
				if let activity = session.activity {
					Text(activity)
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.lineLimit(3)
				}
			}
		}
		.padding(SessionRowSize.sidePadding)
	}

	private func row(_ style: StateStyle) -> some View {
		HStack(alignment: .center, spacing: SessionRowSize.textGap) {
			avatar(style)
			VStack(alignment: .leading, spacing: 3) {
				nameLine
				// Left out where it only repeats the section ("Working" under "Working");
				// kept where it tells rows in one section apart, like a shell command.
				if style.label != SessionGroup(session.state).title {
					Text(style.label)
						.font(.footnote.weight(.semibold))
						.foregroundStyle(.secondary)
				}
				if let title = shownTitle {
					Text(title)
						.font(.subheadline)
						.lineLimit(1)
				}
				if let activity = session.activity {
					Text(activity)
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.lineLimit(2)
				}
			}
		}
		.padding(.horizontal, SessionRowSize.sidePadding)
		.padding(.vertical, 10)
	}

	private func compact(_ style: StateStyle) -> some View {
		HStack(alignment: .center, spacing: SessionRowSize.textGap) {
			avatar(style)
			VStack(alignment: .leading, spacing: 2) {
				nameLine
				// One line: the title says what the session was about, which is what tells
				// one finished session from the next; the last words are a tap away.
				if let line = shownTitle ?? session.activity {
					Text(line)
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.lineLimit(1)
				}
			}
		}
		.padding(.horizontal, SessionRowSize.sidePadding)
		.padding(.vertical, 8)
	}

	// MARK: Parts

	private var nameLine: some View {
		HStack(alignment: .firstTextBaseline, spacing: 6) {
			Text(session.displayName)
				.font(.headline)
				.lineLimit(1)
				.layoutPriority(1)
			if let level = session.level, level > 0 {
				LevelChip(level: level)
			}
			Spacer(minLength: 8)
			if let age {
				Text(Age.short(age))
					.font(.footnote)
					.foregroundStyle(.secondary)
					.monospacedDigit()
			}
		}
	}

	private func avatar(_ style: StateStyle) -> some View {
		let look = CharacterLook(session)
		// Receded by opacity alone. Desaturating as well was tried first and turned three of
		// the six sheets (white and gray hair, pale shirts) into identical gray blobs, which
		// threw away the one thing the worker is there for: telling sessions apart.
		return CharacterView(look: look, id: session.id, scale: size.spriteScale, rows: size.spriteRows, active: active)
			.opacity(look.receded ? 0.7 : 1)
			.padding(size == .compact ? 2 : 4)
			.background(
				// Concentric with the card it sits in.
				RoundedRectangle(cornerRadius: Theme.innerRadius(padding: SessionRowSize.sidePadding), style: .continuous)
					.fill(look.marker == nil ? Color(.tertiarySystemFill) : style.color.opacity(0.16))
			)
			.overlay(alignment: .topTrailing) {
				if look.marker != nil {
					MarkerBadge(color: style.color)
						.offset(x: 7, y: -7)
				} else if session.unread == true {
					UnreadDot().offset(x: 5, y: -5)
				}
			}
			// A session both waiting on you and unread: the "!" keeps the corner it owns,
			// and the dot takes the other one.
			.overlay(alignment: .topLeading) {
				if look.marker != nil, session.unread == true {
					UnreadDot().offset(x: -5, y: -5)
				}
			}
			.frame(minWidth: slot)
	}

	/// The title, when it says something the name does not.
	private var shownTitle: String? {
		guard let title = session.title, !title.isEmpty, title != session.displayName else { return nil }
		return title
	}

	/// "Permission prompt", "Input needed": the server's own words, else the state's.
	private func waiting(_ style: StateStyle) -> String {
		guard session.state != .error, let why = session.waitingFor, !why.isEmpty else { return style.label }
		return why.prefix(1).uppercased() + why.dropFirst()
	}

	/// One sentence, in the order someone scanning by ear wants it, with everything the row
	/// shows: a card says what it is waiting for ("Permission prompt"), not just "Needs
	/// you", and the dot and the chip are said, not only drawn.
	func spoken(_ style: StateStyle) -> String {
		var parts = [session.displayName, size == .card ? waiting(style) : style.label]
		if session.unread == true { parts.append("unread") }
		if let level = session.level, level > 0 { parts.append("level \(min(99, level))") }
		if let title = shownTitle { parts.append(title) }
		if let activity = session.activity { parts.append(activity) }
		if let age { parts.append("last active \(Age.spoken(age))") }
		return parts.joined(separator: ", ")
	}
}

/// The office's raised hand: a "!" in the state's color, pinned to the worker's corner.
private struct MarkerBadge: View {
	let color: Color
	@ScaledMetric(relativeTo: .body) private var size: CGFloat = 20

	var body: some View {
		Image(systemName: "exclamationmark")
			.font(.system(size: size * 0.55, weight: .heavy))
			.foregroundStyle(.white)
			.frame(width: size, height: size)
			.background(color, in: Circle())
			// A ring in the page's own color, so the badge reads as sitting on top of the
			// tile rather than bleeding into it.
			.overlay(Circle().strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 2))
	}
}

/// Unread, in the worker's corner where the "!" sits, so it no longer shoves the name
/// right. Gold, the app's own color: unread is the browser's "something to look at" mark,
/// and blue would read as a system notification badge.
private struct UnreadDot: View {
	@ScaledMetric(relativeTo: .body) private var size: CGFloat = 12

	var body: some View {
		Circle()
			.fill(Theme.gold)
			.frame(width: size, height: size)
			.overlay(Circle().strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 2))
	}
}

/// "Lv 7": the office shows every worker's level, and it is the one number that says how
/// much a session has done.
struct LevelChip: View {
	let level: Int

	var body: some View {
		Text("Lv \(min(99, level))")
			.font(.caption2.weight(.semibold))
			.monospacedDigit()
			.foregroundStyle(.secondary)
			.padding(.horizontal, 5)
			.padding(.vertical, 1)
			.background(Color(.tertiarySystemFill), in: Capsule())
			.lineLimit(1)
			.fixedSize()
	}
}

/// The system's row highlight, for rows that are no longer in a `List`.
struct SessionRowPressStyle: ButtonStyle {
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.background(configuration.isPressed ? Color(.systemFill) : .clear)
	}
}
