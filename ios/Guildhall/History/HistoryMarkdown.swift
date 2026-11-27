import SwiftUI

/// An assistant reply's shape: headings, code, and prose.
///
/// `AttributedString(markdown:)` alone draws only the inline half — bold, code spans,
/// links — and its full-syntax mode drops the line breaks between blocks, which ran a
/// reply's bullets together into one paragraph. So the blocks are found here, line by
/// line, and only the text inside each is handed to it. The browser does the same
/// split (`web/md.ts`), for the reason it gives: drawing a reply flat is what made a
/// TL;DR impossible to find without reading the whole message.
enum MarkdownBlock: Equatable, Sendable {
	case heading(level: Int, text: String)
	/// Fenced code, kept exactly as written: reflowed code cannot be trusted to read.
	case code(String)
	/// Ordinary lines, bullets included, with their line breaks.
	case prose(String)

	static func parse(_ text: String) -> [MarkdownBlock] {
		var blocks: [MarkdownBlock] = []
		var prose: [Substring] = []
		var code: [Substring]?
		func endProse() {
			let joined = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
			if !joined.isEmpty { blocks.append(.prose(joined)) }
			prose = []
		}
		for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
			let trimmed = line.drop { $0 == " " }
			if trimmed.hasPrefix("```") {
				if let open = code {
					blocks.append(.code(open.joined(separator: "\n")))
					code = nil
				} else {
					endProse()
					code = []
				}
				continue
			}
			if code != nil {
				code?.append(line)
				continue
			}
			let hashes = trimmed.prefix { $0 == "#" }.count
			if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
				endProse()
				blocks.append(.heading(level: hashes, text: trimmed.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces)))
				continue
			}
			prose.append(line)
		}
		// An unclosed fence is still code: a reply cut off by the server's cap ends mid-block.
		if let open = code { blocks.append(.code(open.joined(separator: "\n"))) }
		endProse()
		return blocks
	}

	/// Inline markdown with the line breaks kept; the raw text when it does not parse.
	static func inline(_ text: String) -> AttributedString {
		let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
		return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
	}
}

/// A reply drawn block by block.
struct MarkdownText: View {
	let text: String

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
				switch block {
				case .heading(let level, let words):
					Text(MarkdownBlock.inline(words))
						.font(level <= 2 ? .headline : .subheadline.weight(.semibold))
						.foregroundStyle(.tint)
						.accessibilityAddTraits(.isHeader)
				case .code(let code):
					ScrollView(.horizontal) {
						Text(code)
							.font(.footnote.monospaced())
							.fixedSize(horizontal: true, vertical: false)
							.padding(8)
					}
					.background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
				case .prose(let words):
					Text(MarkdownBlock.inline(words))
				}
			}
		}
		.textSelection(.enabled)
	}
}
