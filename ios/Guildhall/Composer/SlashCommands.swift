import Foundation

/// One entry of `GET /api/commands` (API.md "Phases 2 and 3", `src/data/commands.ts:21-27`).
struct SlashCommand: Sendable, Equatable, Hashable {
	/// Without the slash.
	var name: String
	var description: String
	/// `skill`, `user`, `project`, `plugin` or `built-in`. Kept as the server's word, so
	/// a scope a newer server adds is shown rather than failing the whole list.
	var scope: String
}

/// The slash menu's rules, as the browser has them (`web/slashmenu.ts`, `web/dom.ts:178-188`,
/// `web/termform.ts:126-136`). Pure, so they are tested without a screen.
///
/// Claude Code's own autocomplete cannot help: guildhall sends a line and its return in
/// one call, so the program never sees the keystrokes that would open its menu. The
/// name has to be right before it leaves the phone.
enum SlashMenuRules {
	/// The browser shows at most this many rows (`web/slashmenu.ts:62`).
	static let maxRows = 40

	/// What to filter by while the draft IS a command being written — a slash and no
	/// space yet — or nil. Once there is a space the argument has started, and a list of
	/// commands is in the way (`web/termform.ts:131-136`).
	static func query(in draft: String) -> String? {
		guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return nil }
		return String(draft.dropFirst())
	}

	/// The browser's filter: case-insensitive substring of the name, in the server's own
	/// order, the first 40. No ranking: the browser has none, and the same list in two
	/// orders on two clients would be a confusion of its own.
	static func matches(_ commands: [SlashCommand], query: String) -> [SlashCommand] {
		let q = query.lowercased()
		let hits = q.isEmpty ? commands : commands.filter { $0.name.lowercased().contains(q) }
		return Array(hits.prefix(maxRows))
	}

	/// "13 commands", or "4 of 13" once filtered; always shown, because somebody who can
	/// see four rows of a scrolling list cannot otherwise tell whether that is all.
	static func count(shown: Int, of total: Int) -> String {
		guard total > 0 else { return "" }
		return shown == total ? "\(total) commands" : "\(shown) of \(total)"
	}

	/// `/name ` put into `text` at its end, replacing a partly typed command there.
	///
	/// INSERTED, never assigned: assigning threw away whatever was already in the box
	/// (`web/slashmenu.ts:104-106`). A partial command begins at a slash that starts the
	/// text or follows a space, so `/imp` becomes `/impeccable `, not `/imp/impeccable `.
	/// The caret is always at the end here: a SwiftUI text field on iOS 17 does not say
	/// where it is.
	static func insert(_ name: String, into text: String) -> String {
		let start = text.lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
		let cut = text[start...].hasPrefix("/") ? start : text.endIndex
		return String(text[..<cut]) + "/\(name) "
	}
}
