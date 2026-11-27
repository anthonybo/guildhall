import SwiftUI

/// The answer keys, in one compact row above the composer.
///
/// Always shown, where the browser hides them behind a toggle that is off by
/// default: here they are one 34pt row that scrolls sideways, against the browser's
/// two rows of 44px buttons, and a session blocked on a question is the main reason
/// to open this screen from a notification.
struct TerminalKeyBar: View {
	let model: TerminalModel

	var body: some View {
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 6) {
				ForEach(TerminalKey.allCases, id: \.self) { key in
					Button {
						Task { await model.press(key) }
					} label: {
						Text(key.label)
							.font(.system(size: 14, weight: .medium, design: .monospaced))
							.lineLimit(1)
							.padding(.horizontal, 10)
							.frame(minWidth: 40, minHeight: 34)
					}
					.buttonStyle(.bordered)
					.buttonBorderShape(.roundedRectangle(radius: 7))
					.accessibilityLabel(key.meaning)
					.accessibilityIdentifier("key-\(key.rawValue)")
					.disabled(model.halted)
				}
			}
			.padding(.horizontal, 8)
		}
		.padding(.vertical, 5)
		.sensoryFeedback(.impact(weight: .light), trigger: model.keyPresses)
	}
}

/// The message box and Send.
///
/// Multiline so a long message can be read while it is written, but a message is one
/// line to the server (`src/ask.ts:24`): Return sends, and a line break that arrives
/// any other way (a paste) becomes a space, as the browser's single-line input does.
///
/// Above it, while there is anything to show: the slash commands matching a command
/// being typed, and a chip per attached picture.
struct TerminalComposer: View {
	@Bindable var model: TerminalModel
	@FocusState private var focused: Bool

	var body: some View {
		VStack(spacing: 0) {
			SlashMenuList(composer: model.composer, draft: model.draft)
			AttachmentStrip(composer: model.composer)
			box
		}
		.sensoryFeedback(.success, trigger: model.sendsConfirmed)
	}

	private var box: some View {
		HStack(alignment: .bottom, spacing: 8) {
			if !model.draft.isEmpty || model.canUndoClear {
				Button {
					model.clearDraft()
				} label: {
					Image(systemName: model.canUndoClear ? "arrow.uturn.backward" : "xmark")
						.frame(width: 36, height: 36)
				}
				.buttonStyle(.bordered)
				.accessibilityLabel(model.canUndoClear ? "Put back what was cleared" : "Clear the message")
				.accessibilityIdentifier("terminal-clear")
			}
			AttachButton(composer: model.composer, disabled: model.halted)
			VStack(alignment: .trailing, spacing: 2) {
				TextField("Type into this session…", text: $model.draft, axis: .vertical)
					.lineLimit(1...5)
					.font(.system(size: 16, design: .monospaced))
					.textInputAutocapitalization(.sentences)
					.submitLabel(.send)
					.focused($focused)
					.padding(.horizontal, 10)
					.padding(.vertical, 8)
					.background(RoundedRectangle(cornerRadius: 8).fill(Color(uiColor: .secondarySystemBackground)))
					.accessibilityIdentifier("terminal-composer")
					.onChange(of: model.draft) { old, new in typed(old, new) }
				if model.draft.count > TerminalModel.maxCharacters - 2_000 {
					Text("\(model.draft.count) / \(TerminalModel.maxCharacters)")
						.font(.caption2.monospacedDigit())
						.foregroundStyle(model.tooLong ? .red : .secondary)
				}
			}
			Button {
				Task { await model.send() }
			} label: {
				Group {
					if model.sending {
						ProgressView()
					} else {
						Image(systemName: "arrow.up")
							.fontWeight(.bold)
					}
				}
				.frame(width: 36, height: 36)
			}
			.buttonStyle(.borderedProminent)
			// Not while a picture is on its way: its path is not in the text yet, and the
			// message would go without it.
			.disabled(!model.hasText || model.sending || model.tooLong || model.halted || model.composer.busy)
			.accessibilityLabel(model.sending ? "Sending" : model.composer.busy ? "Send, after the picture is attached" : "Send")
			.accessibilityIdentifier("terminal-send")
		}
		.padding(.horizontal, 8)
		.padding(.bottom, 8)
	}

	/// Return at the end of the text sends; any other line break becomes a space.
	private func typed(_ old: String, _ new: String) {
		model.edited()
		model.composer.draftChanged(new)
		guard new.contains(where: \.isNewline) else { return }
		if new.last?.isNewline == true, String(new.dropLast()) == old {
			model.draft = old
			Task { await model.send() }
			return
		}
		model.draft = TerminalModel.oneLine(new)
	}
}

/// The line above the composer: a send's note, or why it failed with a way to retry
/// it under the same key.
struct TerminalNote: View {
	let model: TerminalModel

	var body: some View {
		if let note = model.note {
			HStack(alignment: .firstTextBaseline, spacing: 8) {
				Text(note)
					.font(.footnote)
					.frame(maxWidth: .infinity, alignment: .leading)
					.accessibilityIdentifier("terminal-note")
				if model.sendFailed, model.hasText {
					Button("Retry") { Task { await model.send() } }
						.font(.footnote.bold())
						.disabled(model.sending)
						.accessibilityIdentifier("terminal-retry")
				}
				Button {
					model.dismissNote()
				} label: {
					Image(systemName: "xmark")
				}
				.font(.footnote)
				.accessibilityLabel("Dismiss")
			}
			.padding(.horizontal, 12)
			.padding(.vertical, 8)
			.background(model.sendFailed ? Color.orange.opacity(0.15) : Color.accentColor.opacity(0.12))
			.sensoryFeedback(.error, trigger: model.sendFailed) { _, failed in failed }
		}
	}
}
