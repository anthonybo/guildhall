import Foundation

/// The links on a screen, found in the lines the screen draws, so a tap on one opens it.
///
/// A link longer than the terminal is wide runs off the right edge and carries on at the
/// start of the next row. Both halves open the WHOLE address: half a URL opens a 404, or
/// worse, someone else's page. A phone-fitted terminal is narrow enough that a GitHub
/// link wraps; the Mac's own are 252 columns, where in a scan of every workspace's
/// scrollback (2026-11-28) not one link reached the edge.
enum TerminalLinks {
	/// A link on one drawn line: `range` in characters of the line's text.
	struct Mark: Equatable, Sendable {
		var line: Int
		var range: Range<Int>
		var url: URL
	}

	static func marks(_ lines: [TerminalLine], columns: Int) -> [Mark] {
		// Trailing blanks dropped: Claude Code pads its prompt box's rows with them.
		let texts = lines.map { l in
			l.kind == .text || l.kind == .fixed ? String(l.runs.map(\.text).joined().reversed().drop(while: \.isWhitespace).reversed()) : ""
		}
		var out: [Mark] = []
		// Characters already part of a link carried over from the row above.
		var carried: [Int: Int] = [:]
		for (i, text) in texts.enumerated() {
			// Claude Code wraps its own text, and indents the continuation to line up with
			// the line it continues: a reply's two spaces, the prompt box's "❯ ". So the
			// rest of a link starts after that indent, not at column 0 (seen on this
			// session's 84-column screen: "  https://…?te" then "  st=wrap&from=phone").
			let indent = text.prefixMatch(of: /\s*(?:[❯⏺•›>*\-]\s)?/)?.output.count ?? 0
			for (range, url) in Links.find(text) {
				let start = text.distance(from: text.startIndex, to: range.lowerBound)
				guard start >= carried[i, default: 0] else { continue }
				var pieces = [(i, start..<text.distance(from: text.startIndex, to: range.upperBound))]
				var href = String(text[range])
				// Everything from the link to the row's end, unbroken. Not the link itself: a
				// row that breaks at "https://example." has its full stop trimmed as
				// punctuation, and only the next row shows it was the middle of a host.
				var tail = String(text[range.lowerBound...])
				var j = i
				// Off the edge: the row is full and the link runs to its end with no space.
				// "Full" is one short for an indented row: the prompt box wraps a column
				// before the edge (83 of 84, same screen). Only when indented, because at
				// column 0 a link that merely ends there would swallow the next row's word.
				while !tail.contains(where: \.isWhitespace), lines[j].used >= columns - (indent > 0 ? 1 : 0),
				      j + 1 < lines.count, lines[j + 1].id == lines[j].id + 1 {
					let next = texts[j + 1]
					guard next.count > indent, next.prefix(indent).allSatisfy(\.isWhitespace),
					      !next.dropFirst(indent).first!.isWhitespace else { break }
					let joined = tail + next.dropFirst(indent)
					guard let first = Links.find(joined).first, first.range.lowerBound == joined.startIndex else { break }
					let more = joined.distance(from: joined.startIndex, to: first.range.upperBound) - tail.count
					guard more > 0 else { break }
					pieces[pieces.count - 1].1 = pieces[pieces.count - 1].1.lowerBound..<texts[j].count
					j += 1
					pieces.append((j, indent..<indent + more))
					carried[j] = indent + more
					href = String(joined[first.range])
					tail += next.dropFirst(indent)
				}
				let whole = URL(string: href) ?? url
				out += pieces.map { Mark(line: $0.0, range: $0.1, url: whole) }
			}
		}
		return out
	}

	/// Each link once, top to bottom.
	static func urls(_ marks: [Mark]) -> [URL] {
		var seen = Set<URL>()
		return marks.map(\.url).filter { seen.insert($0).inserted }
	}

	/// The marks as `.link` on the drawn text: SwiftUI's `Text` opens one on a tap.
	static func apply(_ marks: [Mark], to lines: inout [TerminalLine]) {
		for m in marks {
			guard var a = lines[m.line].attributed, m.range.upperBound <= a.characters.count else { continue }
			let lo = a.characters.index(a.startIndex, offsetBy: m.range.lowerBound)
			let hi = a.characters.index(a.startIndex, offsetBy: m.range.upperBound)
			a[lo..<hi].link = m.url
			a[lo..<hi].underlineStyle = .single
			lines[m.line].attributed = a
			if !lines[m.line].links.contains(m.url) { lines[m.line].links.append(m.url) }
		}
	}
}
