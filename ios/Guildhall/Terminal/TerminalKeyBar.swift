import SwiftUI

/// The answer keys, in one row above the composer that scrolls sideways.
///
/// Always shown, where the browser hides them behind a toggle that is off by
/// default: a session blocked on a question is the main reason to open this screen
/// from a notification, and the arrows, Return and Esc are how it is answered.
///
/// Each key is a full 44pt target (Apple's minimum; the first build's 34pt keys were
/// easy to miss with a thumb), drawn as a quiet filled key rather than a tinted
/// button: there are eight of them, and eight gold buttons shouted over the screen
/// they exist to answer.
struct TerminalKeyBar: View {
	let model: TerminalModel
	/// Show the Backlog key (`BacklogKey.offered`), with the tab's backlog pane if open.
	var backlog = false
	var backlogPane: TerminalPane?

	private static let fade: CGFloat = 32

	var body: some View {
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 8) {
				// First while typing: put the keyboard away to read the screen. Nothing did,
				// and with it up the screen being answered was a strip at the top.
				if model.composing {
					Button {
						model.composing = false
					} label: {
						Image(systemName: "keyboard.chevron.compact.down")
							.font(.body.weight(.medium))
							.frame(minWidth: 52)
					}
					.buttonStyle(KeyStyle())
					.accessibilityLabel("Hide the keyboard")
					.accessibilityIdentifier("key-hide-keyboard")
				}
				// Before the answer keys, which run off the edge: it is asked for by name, and
				// a key that has to be scrolled to is one nobody knows is there.
				if backlog {
					BacklogKey(model: model, pane: backlogPane)
						.menuStyle(.button)
						.buttonStyle(KeyStyle())
				}
				ForEach(TerminalKey.allCases, id: \.self) { key in
					Button {
						// Queued here, synchronously, so presses keep their order.
						model.press(key)
					} label: {
						face(key)
					}
					.buttonStyle(KeyStyle())
					.accessibilityLabel(key.meaning)
					.accessibilityIdentifier("key-\(key.rawValue)")
					.disabled(model.halted)
				}
			}
		}
		// Margins on the scrolled content, not padding inside it, so a key scrolled to the
		// end stops clear of the edge. The trailing one is wider than the fade below, so the
		// last key, scrolled to, is out of it.
		.contentMargins(.leading, 12, for: .scrollContent)
		.contentMargins(.trailing, Self.fade + 8, for: .scrollContent)
		// The keys run off the right edge through a fade, so a key there reads as the start
		// of more rather than as clipped: at rest "Mode" ended exactly at the screen edge
		// on every phone measured, and nothing said Interrupt and the rest were after it.
		.mask {
			HStack(spacing: 0) {
				Color.black
				LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .leading, endPoint: .trailing)
					.frame(width: Self.fade)
			}
		}
		.padding(.vertical, 6)
		.sensoryFeedback(.impact(weight: .light), trigger: model.keyPresses)
	}

	@ViewBuilder private func face(_ key: TerminalKey) -> some View {
		if let symbol = key.symbol {
			Image(systemName: symbol)
				.font(.body.weight(.medium))
				.frame(minWidth: 52)
		} else {
			Text(key.label)
				.font(.subheadline.weight(.medium))
				.lineLimit(1)
				.padding(.horizontal, 14)
		}
	}
}

/// A key on a keyboard: secondary fill, primary ink, darker while held. System fills,
/// so it reads on the light and the dark background alike.
private struct KeyStyle: ButtonStyle {
	@Environment(\.isEnabled) private var enabled

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.foregroundStyle(enabled ? Color.primary : Color.secondary)
			.frame(minWidth: 44, minHeight: 44)
			.background(
				configuration.isPressed ? Color(uiColor: .systemFill) : Color(uiColor: .secondarySystemFill),
				in: RoundedRectangle(cornerRadius: 10, style: .continuous)
			)
			.contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
			.opacity(enabled ? 1 : 0.5)
	}
}
