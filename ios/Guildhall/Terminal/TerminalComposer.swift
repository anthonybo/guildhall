import SwiftUI

/// The message box and Send, laid out as Messages lays out its own: the attach and
/// slash buttons on the left, a rounded field that grows with what is typed, and a
/// filled arrow to send on the right.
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
	/// The attach and slash buttons while typing: tucked behind one chevron, as Messages
	/// tucks its apps, so the box gets the whole width. They took a quarter of the row and
	/// left the text wrapping every few words ("the text box is still small").
	@State private var toolsOpen = false

	var body: some View {
		VStack(spacing: 0) {
			SlashMenuList(composer: model.composer, draft: model.draft)
			AttachmentStrip(composer: model.composer)
			box
		}
		.sensoryFeedback(.success, trigger: model.sendsConfirmed)
		.onChange(of: focused) { _, now in
			model.composing = now
			if !now { toolsOpen = false }
		}
		.onChange(of: model.draft) { old, now in
			guard now.isEmpty, !old.isEmpty else { return }
			#if DEBUG
			UITesting.handBack(old)
			#endif
			Task { await TextFieldSync.emptied(of: old) { model.draft.isEmpty } }
		}
		.onChange(of: model.composing) { _, now in if !now { focused = false } }
	}

	/// Tucked only once something is typed: on an empty box the buttons are what a
	/// person reaches for first, and "/" is how the commands are found.
	private var toolsTucked: Bool { focused && !model.draft.isEmpty && !toolsOpen }

	private var box: some View {
		HStack(alignment: .bottom, spacing: 2) {
			if toolsTucked {
				Button {
					withAnimation(.snappy) { toolsOpen = true }
				} label: {
					Image(systemName: "chevron.right.circle.fill")
						.font(.title2)
						.symbolRenderingMode(.hierarchical)
						.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
						.frame(width: 44, height: 44)
						.contentShape(Rectangle())
				}
				.buttonStyle(.borderless)
				.accessibilityLabel("Attach a picture or a command")
				.accessibilityIdentifier("composer-tools")
				.transition(.opacity)
			} else {
				AttachButton(composer: model.composer, disabled: model.halted)
				SlashButton(composer: model.composer, disabled: model.halted)
			}
			VStack(alignment: .trailing, spacing: 2) {
				if model.draft.count > TerminalModel.maxCharacters - 2_000 {
					Text("\(model.draft.count) / \(TerminalModel.maxCharacters)")
						.font(.caption2.monospacedDigit())
						.foregroundStyle(model.tooLong ? .red : .secondary)
						.padding(.trailing, 14)
				}
				field
			}
			.padding(.leading, 4)
			send
		}
		.padding(.horizontal, 6)
		.padding(.vertical, 6)
	}

	/// The rounded field. One line tall when empty, growing to eight as the message does,
	/// then scrolling inside itself; the keyboard can be put away to read the screen.
	private var field: some View {
		let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
		return HStack(alignment: .bottom, spacing: 0) {
			TextField("Type into this session…", text: $model.draft, axis: .vertical)
				.lineLimit(1...8)
				.font(.body)
				.textInputAutocapitalization(.sentences)
				.submitLabel(.send)
				.focused($focused)
				// 11 + a body line + 11 is 44: one line of field is one touch target tall.
				.padding(.vertical, 11)
				.padding(.leading, 16)
				.padding(.trailing, showsClear ? 0 : 16)
				.accessibilityIdentifier("terminal-composer")
				.onChange(of: model.draft) { old, new in typed(old, new) }
			if showsClear { clear }
		}
		.frame(minHeight: 44)
		// The tap that focuses the field from its padding is on the background only: on
		// the whole row it competed with the field's own taps for the caret and the edit
		// menu (found in review).
		// Tertiary background: white in light mode as before, and in dark a step above the
		// terminal's #1e1e1e rather than a black hole cut into it.
		.background(shape.fill(Color(uiColor: .tertiarySystemBackground)).onTapGesture { focused = true })
		.overlay(shape.strokeBorder(Color(uiColor: .separator)).allowsHitTesting(false))
	}

	private var showsClear: Bool { !model.draft.isEmpty || model.canUndoClear }

	/// Inside the field, where a search field keeps its own: it acts on the text, so it
	/// sits with the text rather than among the buttons that add to it.
	private var clear: some View {
		Button {
			model.clearDraft()
		} label: {
			Image(systemName: model.canUndoClear ? "arrow.uturn.backward.circle.fill" : "xmark.circle.fill")
				.font(.body)
				// `Color`: in a button the hierarchical `.secondary` is a shade of the tint.
				.foregroundStyle(Color(uiColor: .tertiaryLabel))
				.frame(width: 40, height: 44)
				.contentShape(Rectangle())
		}
		.buttonStyle(.borderless)
		.accessibilityLabel(model.canUndoClear ? "Put back what was cleared" : "Clear the message")
		.accessibilityIdentifier("terminal-clear")
	}

	/// Not while a picture is on its way: its path is not in the text yet, and the
	/// message would go without it.
	private var canSend: Bool {
		model.hasText && !model.sending && !model.tooLong && !model.halted && !model.composer.busy
	}

	private var send: some View {
		Button {
			Task { await model.send() }
		} label: {
			Group {
				if model.sending {
					ProgressView()
				} else {
					// The arrow in the background color on a disc in the tint, gray when it
					// cannot send: an empty disc is what tells you why nothing happens.
					Image(systemName: "arrow.up.circle.fill")
						.symbolRenderingMode(.palette)
						.foregroundStyle(
							Color(uiColor: .systemBackground),
							canSend ? Theme.gold : Color(uiColor: .systemGray3))
						// Large scale: at plain `.title` the disc read smaller than Messages'
						// beside the taller field (seen in the first screenshots).
						.font(.title)
						.imageScale(.large)
						.fontWeight(.semibold)
						// Its frame is a fixed 44 pt, so the symbol stops growing where it
						// would spill into the field at accessibility sizes.
						.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
				}
			}
			.frame(width: 44, height: 44)
			.contentShape(Rectangle())
		}
		.buttonStyle(.borderless)
		.disabled(!canSend)
		.accessibilityLabel(model.sending ? "Sending" : model.composer.busy ? "Send, after the picture is attached" : "Send")
		.accessibilityIdentifier("terminal-send")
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
/// it under the same key. A rounded banner rather than a full-width strip, so it reads
/// as a message about the box below it and not as part of the terminal above.
struct TerminalNote: View {
	let model: TerminalModel

	var body: some View {
		if let note = model.note {
			HStack(spacing: 10) {
				Image(systemName: model.sendFailed ? "exclamationmark.triangle.fill" : "info.circle.fill")
					.foregroundStyle(model.sendFailed ? Color.orange : Theme.gold)
					.accessibilityHidden(true)
				Text(note)
					.font(.footnote)
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(.vertical, 10)
					.accessibilityIdentifier("terminal-note")
				if model.sendFailed, model.hasText {
					Button("Retry") { Task { await model.send() } }
						.font(.footnote.weight(.semibold))
						.buttonStyle(.bordered)
						.disabled(model.sending)
						.accessibilityIdentifier("terminal-retry")
				}
				Button {
					model.dismissNote()
				} label: {
					Image(systemName: "xmark")
						.font(.footnote.weight(.semibold))
						.foregroundStyle(.secondary)
						.frame(width: 44, height: 44)
						.contentShape(Rectangle())
				}
				.buttonStyle(.borderless)
				.accessibilityLabel("Dismiss")
			}
			.padding(.leading, 14)
			.background(
				RoundedRectangle(cornerRadius: 14, style: .continuous)
					.fill(Color(uiColor: .secondarySystemBackground)))
			.padding(.horizontal, 8)
			.padding(.top, 8)
			.sensoryFeedback(.error, trigger: model.sendFailed) { _, failed in failed }
		}
	}
}
