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
			prose.append(bulleted(line))
		}
		// An unclosed fence is still code: a reply cut off by the server's cap ends mid-block.
		if let open = code { blocks.append(.code(open.joined(separator: "\n"))) }
		endProse()
		return blocks
	}

	/// A list item's `- ` or `* ` as a bullet, indentation kept. The inline parser leaves
	/// list markers as typed, so a reply's list read as "- Apple" on screen.
	static func bulleted(_ line: Substring) -> Substring {
		let indent = line.prefix { $0 == " " }
		let rest = line.dropFirst(indent.count)
		guard rest.hasPrefix("- ") || rest.hasPrefix("* ") else { return line }
		return Substring(indent + "• " + rest.dropFirst(2))
	}

	/// Inline markdown with the line breaks kept; the raw text when it does not parse.
	static func inline(_ text: String) -> AttributedString {
		let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
		// Bare addresses come back linked too, trailing full stop left out: Apple's parser
		// autolinks (checked in `LinkTests`), so the phone needs no linker of its own here.
		return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
	}

	/// A reply as someone pasting it elsewhere wants it: the words without the markup
	/// (`**`, backticks, `##`), code exactly as written, a blank line between blocks.
	static func plainText(_ text: String) -> String {
		parse(text).map { block in
			switch block {
			case .heading(_, let words), .prose(let words): unlinked(inline(words))
			case .code(let code): code
			}
		}
		.joined(separator: "\n\n")
	}

	/// Plain words with each link's address kept after its text — "docs (https://…)" — or a
	/// copied reply lost every URL it linked to (found in review). A bare URL, whose text
	/// already is the address, is not repeated.
	private static func unlinked(_ text: AttributedString) -> String {
		text.runs.map { run in
			let words = String(text[run.range].characters)
			guard let url = run.link?.absoluteString, url != words else { return words }
			return "\(words) (\(url))"
		}
		.joined()
	}

	/// The fenced blocks of a reply, for Copy Code.
	static func codeBlocks(_ text: String) -> [String] {
		parse(text).compactMap { if case .code(let code) = $0, !code.isEmpty { code } else { nil } }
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
						// Weight, not the app's gold: gold is what can be tapped.
						.font(level <= 2 ? .headline : .subheadline.weight(.semibold))
						.accessibilityAddTraits(.isHeader)
				case .code(let code):
					ScrollView(.horizontal) {
						Text(code)
							.font(.footnote.monospaced())
							.fixedSize(horizontal: true, vertical: false)
							.padding(8)
					}
					.background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
				case .prose(let words):
					Text(MarkdownBlock.inline(words))
				}
			}
		}
		// No `.textSelection` here: copying is the row's long-press menu (`copyMenu`),
		// which offers the whole reply, its code, and Select Text for any part of it.
	}
}
