import SwiftUI

/// URLs in terminal output and replies: the browser's `web/links.ts`, rule for rule, so a
/// link the browser underlines is one the phone can tap.
///
/// The rules are the whole difficulty: this is prose, and a link at the end of a sentence
/// is followed by punctuation that is not part of it.
enum Links {
	/// Stops at whitespace and at the brackets and quotes that enclose rather than belong.
	private nonisolated(unsafe) static let pattern = /https?:\/\/[^\s'"`<>()\[\]{}]+/
	/// Trailing characters handed back to the sentence: `see http://host/.` must not take
	/// the full stop, and a link in parentheses must not swallow the closing one.
	private static let trailing: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", ">", "'", "\"", "`"]

	/// Where each link is in `text`, and what it opens.
	static func find(_ text: String) -> [(range: Range<String.Index>, url: URL)] {
		text.matches(of: pattern).compactMap { m in
			var end = m.range.upperBound
			while end > m.range.lowerBound, trailing.contains(text[text.index(before: end)]) { end = text.index(before: end) }
			let range = m.range.lowerBound..<end
			let href = String(text[range])
			// Nothing but punctuation after the scheme is prose, not a link.
			guard let host = href.split(separator: "/", maxSplits: 2).dropFirst().first, !host.isEmpty,
			      let url = URL(string: href) else { return nil }
			return (range, url)
		}
	}

	/// Every distinct link in `text`, first seen first.
	static func urls(_ text: String) -> [URL] {
		var seen = Set<URL>()
		return find(text).map(\.url).filter { seen.insert($0).inserted }
	}

	/// A link short enough for a menu title: the host and the start of the path.
	static func label(_ url: URL) -> String {
		let s = url.absoluteString.replacing(/^https?:\/\//, with: "")
		return s.count > 40 ? s.prefix(39) + "…" : s
	}
}

/// Open and Copy for each link, for a long-press menu: a link inside a long press is
/// taken by the menu, and a link to the Mac's own `localhost` opens nothing on a phone,
/// so copying it has to be one press away. The newest — the last in the text — first.
struct LinkMenuItems: View {
	let urls: [URL]
	/// A screen can hold dozens; past this they stop being a menu.
	static let most = 6

	var body: some View {
		if !urls.isEmpty {
			Section("Links") {
				ForEach(urls.suffix(Self.most).reversed(), id: \.self) { url in
					Menu {
						Link(destination: url) { Label("Open", systemImage: "safari") }
						Button("Copy Link", systemImage: "link") { UIPasteboard.general.string = url.absoluteString }
						ShareLink(item: url)
					} label: {
						Label(Links.label(url), systemImage: "link")
					}
				}
			}
		}
	}
}
