import SwiftUI

/// One row of the history. Which runs, steps and thoughts are open is held by the
/// list (`expanded`), not by the rows: a lazy stack discards rows scrolled far away,
/// and state kept in them would close everything the reader had opened.
struct HistoryRowView: View {
	let row: HistoryRow
	let images: HistoryImages
	@Binding var expanded: Set<String>

	var body: some View {
		switch row.content {
		case .you(let text, let date, let queued):
			YouCard(text: text, date: date, queued: queued)
		case .notice(let words):
			Text(words)
				.font(.caption)
				.foregroundStyle(.secondary)
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(.horizontal, 8)
				.padding(.vertical, 4)
				.overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
		case .reply(let text):
			MarkdownText(text: text)
				.frame(maxWidth: .infinity, alignment: .leading)
		case .thinking(let text):
			DisclosureGroup(isExpanded: $expanded.member(row.id)) {
				Text(text)
					.italic()
					.foregroundStyle(.secondary)
					.textSelection(.enabled)
					.frame(maxWidth: .infinity, alignment: .leading)
					.padding(.top, 4)
			} label: {
				Label("Thinking", systemImage: "brain")
					.font(.subheadline)
					.foregroundStyle(.secondary)
			}
		case .run(let steps):
			RunView(id: row.id, steps: steps, expanded: $expanded)
		case .image(let ref, let caption, let pasted):
			HistoryImageView(ref: ref, caption: pasted ? "Pasted picture" : caption, images: images)
		case .other(let text):
			Text(text)
				.font(.callout)
				.foregroundStyle(.secondary)
				.textSelection(.enabled)
				.frame(maxWidth: .infinity, alignment: .leading)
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

/// A message you typed: a card of its own, because three of them in ninety-four
/// entries are the only way to find your place (`web/transcript.ts:75-82`). Pink,
/// the browser's `--color-you`: a color nothing else in the history uses.
private struct YouCard: View {
	let text: String
	let date: Date?
	let queued: Bool

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			// When, on your messages only: against a landmark, "3 hr. ago" is what turns a
			// wall of conversation into somewhere you can navigate. On every reply it would
			// be noise — they are all within a minute of the message above them.
			HStack(spacing: 4) {
				Text("YOU").fontWeight(.bold)
				if let date {
					Text("·")
					Text(date, format: .relative(presentation: .named))
				}
			}
			.font(.caption)
			.foregroundStyle(Color.pink)
			if queued {
				Text("Sent while Claude was working")
					.font(.caption2)
					.foregroundStyle(.secondary)
			}
			Text(text)
				.textSelection(.enabled)
				.frame(maxWidth: .infinity, alignment: .leading)
		}
		.padding(10)
		.background(Color.pink.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
		.overlay(alignment: .leading) {
			UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8)
				.fill(Color.pink)
				.frame(width: 4)
		}
		.padding(.top, 12)
		.accessibilityElement(children: .combine)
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
					.accessibilityLabel("Failed")
			}
			Text(step.label)
				.font(.footnote.monospaced())
				.lineLimit(3)
		}
		.foregroundStyle(tint)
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
		.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
		.overlay(alignment: .leading) { Rectangle().fill(tint).frame(width: 2) }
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
			Text(tag)
				.font(.caption2)
				.foregroundStyle(color)
			ScrollView(.horizontal) {
				Text(text)
					.font(.caption.monospaced())
					.fixedSize(horizontal: true, vertical: false)
					.textSelection(.enabled)
			}
		}
		.padding(6)
		.overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 2) }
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
