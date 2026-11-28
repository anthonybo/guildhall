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

	/// `insert` for a pick from the full list, which can be opened over any draft: a
	/// word already there is kept apart from the command by a space, where the inline
	/// menu only ever opens on a draft that is the command itself.
	///
	/// The last word is replaced only when it is the start of the command picked (`/com`
	/// for `/compact`). Any word starting with a slash was replaced before, and a path at
	/// the end of the message — `look at /tmp/foo.txt` — was silently erased (found in
	/// review).
	static func insertFromList(_ name: String, into text: String) -> String {
		guard let last = text.last, !last.isWhitespace else { return insert(name, into: text) }
		let word = text.split(whereSeparator: \.isWhitespace).last ?? ""
		let partial = word.hasPrefix("/") && name.lowercased().hasPrefix(word.dropFirst().lowercased())
		return partial ? insert(name, into: text) : text + " /\(name) "
	}

	// MARK: The full list

	/// One group of the full list, under its heading.
	struct Section: Equatable, Identifiable {
		/// The server's scope words it holds; the first is its identity.
		let scopes: [String]
		let title: String
		var commands: [SlashCommand]
		var id: String { scopes[0] }
	}

	/// The headings, in the order a person reaches for them: what every session has,
	/// then what they wrote themselves, then what came with a plugin, then this
	/// project's own. `user` is `~/.claude/commands`, written by the same person as a
	/// skill and used the same way, so the two share a heading.
	static let groups: [(scopes: [String], title: String)] = [
		(["built-in"], "Built In"),
		(["skill", "user"], "Your Skills and Commands"),
		(["plugin"], "Plugins"),
		(["project"], "This Project"),
	]

	/// The full list for `search`, grouped under `groups` in the server's order within
	/// each, with no row limit: this list is for looking through, not completing.
	///
	/// The search matches the name OR the description, unlike the inline menu: whoever
	/// opens the list may know what they want done but not what it is called. A slash
	/// typed out of habit is ignored. A scope a newer server adds gets its own heading
	/// last, under the server's word, rather than being dropped.
	static func sections(_ commands: [SlashCommand], search: String) -> [Section] {
		var q = search.trimmingCharacters(in: .whitespaces).lowercased()
		if q.hasPrefix("/") { q.removeFirst() }
		let hits = q.isEmpty ? commands : commands.filter {
			$0.name.lowercased().contains(q) || $0.description.lowercased().contains(q)
		}
		var out = groups.map { Section(scopes: $0.scopes, title: $0.title, commands: []) }
		for command in hits {
			let scope = command.scope.isEmpty ? "other" : command.scope
			if let i = out.firstIndex(where: { $0.scopes.contains(scope) }) {
				out[i].commands.append(command)
			} else {
				out.append(Section(scopes: [scope], title: scope.capitalized, commands: [command]))
			}
		}
		return out.filter { !$0.commands.isEmpty }
	}
}
