import Foundation

/// One tool call, with the result that answers it when there is one yet.
struct HistoryStep: Equatable, Sendable {
	var call: TranscriptEntry
	var result: TranscriptEntry?

	var failed: Bool { result?.error ?? false }
	/// Whether opening it shows anything: an output, or the change an edit made.
	var opens: Bool { result != nil || call.before != nil || call.after != nil }
	/// `Update(src/a.ts)`, the way the terminal draws the call.
	var label: String {
		let name = TranscriptText.toolName(call.tool)
		return call.text.isEmpty ? name : "\(name)(\(call.text))"
	}
}

/// One row of the history as drawn: prose, a folded run of tool work, or a picture.
struct HistoryRow: Identifiable, Equatable, Sendable {
	enum Content: Equatable, Sendable {
		/// A message you typed — the landmarks a long conversation is navigated by.
		case you(text: String, date: Date?, queued: Bool)
		/// Something Claude Code wrote as if you had said it, as one muted line.
		case notice(String)
		/// The assistant's prose, which carries markdown.
		case reply(String)
		case thinking(String)
		/// A stretch of tool work between two pieces of prose.
		case run([HistoryStep])
		/// `pasted` is a picture you sent; otherwise one a tool read, captioned by it.
		case image(ref: String, caption: String?, pasted: Bool)
		/// A kind from a newer server, shown as plain text rather than dropped.
		case other(String)
	}

	/// Stable across rebuilds of the same page, so a redraw after an update does not
	/// throw away which runs are open or where the reader is.
	let id: String
	let content: Content
	/// When it was written; for a run, when its first step was called.
	var date: Date?
	/// On the first row of each day: that day, drawn as a heading above it. Part of the
	/// row rather than a row of its own, because the list holds the reader's place by the
	/// first row's id, and a heading moves up when an older page of the same day arrives.
	var day: Date?
}

/// Turns a page of entries into rows, folding each stretch of tool work into a run —
/// `build` in `web/transcript.ts:120-165`. Pure, so the pairing is testable.
///
/// Why fold at all: measured over three pages of a real session, tool results were
/// 46.6% of the text and tool calls 19.4%, while your own messages — the thing you
/// navigate by — were 1.9%. Drawn flat, a conversation was "a bunch of useless info".
enum TranscriptLayout {
	/// Marks the first row of each day. Over every page at once: a day can span pages.
	static func marked(_ rows: [HistoryRow], calendar: Calendar = .current) -> [HistoryRow] {
		var last: Date?
		return rows.map { row in
			var row = row
			row.day = nil
			guard let date = row.date else { return row }
			let day = calendar.startOfDay(for: date)
			if day != last { row.day = day }
			last = day
			return row
		}
	}

	static func rows(_ entries: [TranscriptEntry], page: String) -> [HistoryRow] {
		// Results are matched to their call by id, never by position, so a result cannot
		// land under the wrong call if the file ever interleaves them.
		var results: [String: TranscriptEntry] = [:]
		var orphans: [TranscriptEntry] = []
		var calls: [String: TranscriptEntry] = [:]
		for e in entries {
			if e.kind == .result {
				if let call = e.for { results[call] = e } else { orphans.append(e) }
			}
			if e.kind == .tool, let id = e.id { calls[id] = e }
		}

		var rows: [HistoryRow] = []
		var steps: [HistoryStep] = []
		// Pictures a tool read go under the run that read them, as the terminal draws
		// them under the Read, and stay visible when the run is folded.
		var read: [(HistoryRow.Content, Date?)] = []
		func add(_ content: HistoryRow.Content, _ date: Date?) {
			rows.append(HistoryRow(id: "\(page)-\(rows.count)", content: content, date: date))
		}
		func flush() {
			if !steps.isEmpty { add(.run(steps), steps[0].call.date) }
			steps = []
			for (content, date) in read { add(content, date) }
			read = []
		}

		for e in entries {
			switch e.kind {
			case .image:
				guard let ref = e.image, !ref.isEmpty else { continue }
				if let id = e.for {
					read.append((.image(ref: ref, caption: caption(calls[id]), pasted: false), e.date))
				} else {
					flush()
					add(.image(ref: ref, caption: nil, pasted: true), e.date)
				}
			case .tool:
				let result: TranscriptEntry? =
					if let id = e.id { results[id] } else { orphans.isEmpty ? nil : orphans.removeFirst() }
				steps.append(HistoryStep(call: e, result: result))
			case .result:
				continue  // drawn under its call
			case .thinking:
				guard !e.text.isEmpty else { continue }
				flush()
				add(.thinking(e.text), e.date)
			case .text:
				flush()
				if e.role == .user {
					if let notice = TranscriptText.inserted(e.text) {
						add(.notice(notice), e.date)
					} else {
						add(.you(text: TranscriptText.typed(e.text), date: e.date, queued: e.queued), e.date)
					}
				} else {
					add(.reply(e.text), e.date)
				}
			case .other:
				guard !e.text.isEmpty else { continue }
				flush()
				add(.other(e.text), e.date)
			}
		}
		flush()
		return rows
	}

	/// "Read (shot.png)" for a picture a Read returned; the tool's name otherwise.
	private static func caption(_ call: TranscriptEntry?) -> String? {
		guard let call else { return nil }
		let name = TranscriptText.toolName(call.tool)
		guard call.tool == "Read", !call.text.isEmpty else { return name }
		return "\(name) (\(call.text.split(separator: "/").last.map(String.init) ?? call.text))"
	}
}
