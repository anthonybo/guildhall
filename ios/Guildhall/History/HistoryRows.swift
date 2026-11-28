import SwiftUI

/// One row of the history. Which runs, steps and thoughts are open is held by the
/// list (`expanded`), not by the rows: a lazy stack discards rows scrolled far away,
/// and state kept in them would close everything the reader had opened.
struct HistoryRowView: View {
	let row: HistoryRow
	let images: HistoryImages
	@Binding var expanded: Set<String>
	/// The message open in the Select Text sheet, held by the list for the same reason
	/// as `expanded`.
	@Binding var selecting: SelectedText?

	var body: some View {
		switch row.content {
		case .you(let text, let date, let queued):
			YouBubble(text: text, date: date, queued: queued, selecting: $selecting)
		case .notice(let words):
			// Claude Code's words, not yours: a quiet centered line, as a messaging app
			// marks something that happened rather than something said.
			Text(words)
				.font(.footnote)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.center)
				.frame(maxWidth: .infinity)
				.padding(.horizontal, 24)
				.copyMenu(plain: words, codes: [], selecting: $selecting)
		case .reply(let text):
			MarkdownText(text: text)
				.frame(maxWidth: .infinity, alignment: .leading)
				// The menu's preview is the reply itself, so it needs a shape to lift.
				.contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 10))
				.copyMenu(plain: MarkdownBlock.plainText(text), codes: MarkdownBlock.codeBlocks(text), selecting: $selecting)
				.accessibilityIdentifier("history-reply")
		case .thinking(let text):
			DisclosureGroup(isExpanded: $expanded.member(row.id)) {
				Text(text)
					.italic()
					.foregroundStyle(.secondary)
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(.top, 4)
					.copyMenu(plain: text, codes: [], selecting: $selecting)
			} label: {
				Label("Thinking", systemImage: "brain")
					.font(.subheadline)
					.foregroundStyle(Color.secondary)
			}
			// A grey chevron: in the app's gold, one on every fold read as a column of
			// buttons beside the conversation.
			.tint(.secondary)
		case .run(let steps):
			RunView(id: row.id, steps: steps, expanded: $expanded)
				.tint(.secondary)
		case .image(let ref, let caption, let pasted):
			HistoryImageView(ref: ref, caption: pasted ? "Pasted picture" : caption, images: images)
		case .other(let text):
			Text(text)
				.font(.callout)
				.foregroundStyle(.secondary)
				.frame(maxWidth: .infinity, alignment: .leading)
				.copyMenu(plain: text, codes: [], selecting: $selecting)
		}
	}
}

fileprivate extension Binding where Value == Set<String> {
	/// Membership as a toggle, for a `DisclosureGroup`.
	func member(_ key: String) -> Binding<Bool> {
		Binding<Bool>(
			get: { wrappedValue.contains(key) },
			set: { if $0 { wrappedValue.insert(key) } else { wrappedValue.remove(key) } })
	}
}

/// A run of tool work as one line that opens. The line is worth reading folded: how
/// many steps, which tools, and how many failed — so a run that went wrong announces
/// itself, and one you do not need can be skipped without opening it.
private struct RunView: View {
	let id: String
	let steps: [HistoryStep]
	@Binding var expanded: Set<String>

	var body: some View {
		DisclosureGroup(isExpanded: $expanded.member(id)) {
			VStack(alignment: .leading, spacing: 2) {
				ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
					StepView(step: step, open: $expanded.member("\(id).\(index)"))
				}
			}
			.padding(.leading, 4)
		} label: {
			HStack(spacing: 6) {
				Image(systemName: "wrench.and.screwdriver")
					.foregroundStyle(Color.secondary)
					.accessibilityHidden(true)
				HStack(spacing: 2) {
					ForEach(Array(dots.enumerated()), id: \.offset) { _, color in
						Circle().fill(color).frame(width: 7, height: 7)
					}
				}
				.accessibilityHidden(true)
				Text(summary)
					.lineLimit(1)
					.foregroundStyle(failed > 0 ? Color.red : Color.secondary)
			}
			.font(.subheadline)
		}
		.accessibilityHint("Shows each tool step.")
	}

	private var failed: Int { steps.filter(\.failed).count }

	private var summary: String {
		var names: [String] = []
		for s in steps {
			let n = TranscriptText.toolName(s.call.tool)
			if !names.contains(n) { names.append(n) }
		}
		let shown = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? "…" : "")
		let base = "\(steps.count) step\(steps.count == 1 ? "" : "s") · \(shown)"
		return failed > 0 ? "\(base) · \(failed) failed" : base
	}

	/// One dot per class of work, red for a failure: a folded run says what it was
	/// before the words are read.
	private var dots: [Color] {
		var out: [Color] = []
		for s in steps {
			let c = s.failed ? Color.red : ToolTint.color(s.call.tool)
			if !out.contains(c) { out.append(c) }
		}
		return out
	}
}

/// One tool call, with its result or its change folded underneath.
private struct StepView: View {
	let step: HistoryStep
	@Binding var open: Bool

	var body: some View {
		if step.opens {
			DisclosureGroup(isExpanded: $open) {
				detail
			} label: {
				label
			}
		} else {
			label
		}
	}

	private var tint: Color { step.failed ? .red : ToolTint.color(step.call.tool) }

	private var label: some View {
		HStack(alignment: .firstTextBaseline, spacing: 6) {
			if step.failed {
				Image(systemName: "exclamationmark.triangle.fill")
					.foregroundStyle(.red)
					.accessibilityLabel("Failed")
			} else {
				// The class of work as a dot, the words in a text color: cyan and green
				// text on white are under 3:1, and the dot says the same at a glance.
				Circle().fill(tint).frame(width: 7, height: 7)
					.accessibilityHidden(true)
			}
			Text(step.label)
				.font(.footnote.monospaced())
				.foregroundStyle(step.failed ? Color.red : Color.secondary)
				.lineLimit(3)
		}
		.frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
	}

	/// The change first, removed above added, then what came back. An edit's result is
	/// only a receipt, so without the change opening one showed nothing worth opening.
	private var detail: some View {
		VStack(alignment: .leading, spacing: 6) {
			if let before = step.call.before {
				Chunk(text: before, tag: "removed", color: .red)
			}
			if let after = step.call.after {
				Chunk(text: after, tag: step.call.before == nil ? "written" : "added", color: .green)
			}
			if let result = step.result {
				Text(result.text.isEmpty ? (result.error ? "failed, with no output" : "no output") : result.text)
					.font(.caption.monospaced())
					.foregroundStyle(result.error ? Color.red : Color.secondary)
					.textSelection(.enabled)
					.frame(maxWidth: .infinity, alignment: .leading)
			}
		}
		.padding(8)
		.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
	}
}

/// Code from an edit, scrolling sideways rather than wrapping: reflowed code is code
/// you cannot trust to read.
private struct Chunk: View {
	let text: String
	let tag: String
	let color: Color

	var body: some View {
		VStack(alignment: .leading, spacing: 2) {
			Label(tag, systemImage: tag == "removed" ? "minus" : "plus")
				.font(.caption2.weight(.semibold))
				.foregroundStyle(color)
			ScrollView(.horizontal) {
				Text(text)
					.font(.caption.monospaced())
					.fixedSize(horizontal: true, vertical: false)
					.textSelection(.enabled)
			}
		}
		.padding(6)
		// A wash of red or green, as a diff view shades it, rather than a stripe down one side.
		.background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
		.accessibilityElement(children: .combine)
	}
}

/// A tool's color by the class of work it does — the room's palette
/// (`src/data/describe.ts` KIND): blue edits, cyan reads, orange runs, purple searches,
/// green agents. A tool nobody classified stays grey rather than being guessed into a
/// color, because a wrong color is worse than none when it is read at a glance.
enum ToolTint {
	static func color(_ tool: String?) -> Color {
		var name = tool ?? ""
		if name.hasPrefix("mcp__"), let sep = name.dropFirst(5).range(of: "__") { name = String(name[sep.upperBound...]) }
		switch name {
		case "Edit", "Write", "NotebookEdit": return .blue
		case "Read", "WebFetch": return .cyan
		case "Bash": return .orange
		case "Grep", "Glob", "WebSearch": return .purple
		case "Task", "Agent", "Workflow": return .green
		default: return .secondary
		}
	}
}
