import Foundation

/// One thing that happened in a session's conversation, as `/api/transcript` sends it
/// (API.md "Phases 2 and 3", `src/data/history.ts:24-68`).
///
/// Decoded tolerantly on purpose. The server flattens someone else's file format
/// (Claude Code's transcript) and has grown new kinds before; a newer server sending
/// one this app does not know must cost that one row, not the whole page.
struct TranscriptEntry: Decodable, Equatable, Sendable {
	enum Role: Equatable, Sendable {
		case user, assistant
		case other(String)
	}

	enum Kind: Equatable, Sendable {
		case text, thinking, tool, result, image
		/// A kind from a newer server. Kept rather than dropped, so it can still be
		/// shown as plain text if it has any.
		case other(String)
	}

	var at: String
	var role: Role
	var kind: Kind
	var text: String
	/// On an image: `<offset>:<n>`, the `ref` for `/api/history-image`. The pixels are
	/// never in a page — one screenshot is up to 2 MB of base64 (history.ts:33-39).
	var image: String?
	/// On your messages: the byte offset of its line.
	var line: Int?
	/// On your messages: sent while Claude was working, so it arrived between tool calls.
	var queued: Bool
	/// On a tool call: the tool's name.
	var tool: String?
	/// On a tool call: its id, which the result's `for` names.
	var id: String?
	/// On a result: the call it answers. On an image: the call that read it; none means
	/// it was pasted into a message.
	var `for`: String?
	/// On a result: the tool reported failure.
	var error: Bool
	/// On an edit: the text removed and the text that replaced it. The code is in the
	/// call, not the result — the result is only a receipt ("the file has been updated").
	var before: String?
	var after: String?

	init(
		at: String = "", role: Role, kind: Kind, text: String = "", image: String? = nil, line: Int? = nil,
		queued: Bool = false, tool: String? = nil, id: String? = nil, for call: String? = nil, error: Bool = false,
		before: String? = nil, after: String? = nil
	) {
		self.at = at
		self.role = role
		self.kind = kind
		self.text = text
		self.image = image
		self.line = line
		self.queued = queued
		self.tool = tool
		self.id = id
		self.for = call
		self.error = error
		self.before = before
		self.after = after
	}

	private enum Keys: String, CodingKey {
		case at, role, kind, text, image, line, queued, tool, id, `for`, error, before, after
	}

	init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: Keys.self)
		// `kind` is the one field a row cannot be drawn without; everything else has a
		// harmless default, so a missing or mistyped optional never fails the entry.
		let kind = try c.decode(String.self, forKey: .kind)
		self.kind =
			switch kind {
			case "text": .text
			case "thinking": .thinking
			case "tool": .tool
			case "result": .result
			case "image": .image
			default: .other(kind)
			}
		let role = (try? c.decode(String.self, forKey: .role)) ?? "assistant"
		self.role = role == "user" ? .user : role == "assistant" ? .assistant : .other(role)
		at = (try? c.decode(String.self, forKey: .at)) ?? ""
		text = (try? c.decode(String.self, forKey: .text)) ?? ""
		image = try? c.decode(String.self, forKey: .image)
		line = try? c.decode(Int.self, forKey: .line)
		queued = (try? c.decode(Bool.self, forKey: .queued)) ?? false
		tool = try? c.decode(String.self, forKey: .tool)
		id = try? c.decode(String.self, forKey: .id)
		self.for = try? c.decode(String.self, forKey: .for)
		error = (try? c.decode(Bool.self, forKey: .error)) ?? false
		before = try? c.decode(String.self, forKey: .before)
		after = try? c.decode(String.self, forKey: .after)
	}

	/// When it was written, if the server said.
	var date: Date? {
		guard !at.isEmpty else { return nil }
		// Two shapes because Claude Code writes milliseconds and an older line may not;
		// an ISO 8601 style accepts exactly one of them.
		return (try? Date(at, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
			?? (try? Date(at, strategy: .iso8601))
	}
}

/// A list of entries where one that cannot be decoded is skipped instead of failing
/// the rest — the same tolerance as an unknown kind, one level up.
struct LossyEntries: Decodable, Sendable {
	var entries: [TranscriptEntry]

	init(from decoder: Decoder) throws {
		var c = try decoder.unkeyedContainer()
		var out: [TranscriptEntry] = []
		while !c.isAtEnd {
			if let e = try? c.decode(TranscriptEntry.self) {
				out.append(e)
			} else {
				// Consume the bad element, or the container never advances past it.
				_ = try? c.decode(Skip.self)
			}
		}
		entries = out
	}

	/// Decodes anything by reading nothing. A synthesized `Decodable` would demand an
	/// object and throw on a bare number or string — and a throw does not advance the
	/// container, so the loop above would spin on that element forever.
	private struct Skip: Decodable {
		init(from decoder: Decoder) {}
	}
}

/// One page of history, oldest entry first (`src/data/history.ts:70-82`).
struct TranscriptPage: Decodable, Equatable, Sendable {
	var entries: [TranscriptEntry]
	/// Pass back as `before` for the page before this; nil at the start of the file.
	var cursor: Int?
	/// Total bytes in the file.
	var size: Int
	/// On the newest page: where the last COMPLETE line ends, to poll `after` from.
	var end: Int?

	init(entries: [TranscriptEntry], cursor: Int?, size: Int = 0, end: Int? = nil) {
		self.entries = entries
		self.cursor = cursor
		self.size = size
		self.end = end
	}

	private enum Keys: String, CodingKey { case entries, cursor, size, end }

	init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: Keys.self)
		entries = (try? c.decode(LossyEntries.self, forKey: .entries))?.entries ?? []
		cursor = try? c.decode(Int.self, forKey: .cursor)
		size = (try? c.decode(Int.self, forKey: .size)) ?? 0
		end = try? c.decode(Int.self, forKey: .end)
	}
}

/// The answer to `after=<end>`: what was written since, or "too much — start over".
enum TranscriptUpdate: Equatable, Sendable {
	case entries([TranscriptEntry], end: Int)
	/// More than 8 MB since the last look, or the file was replaced (history.ts:110):
	/// reload the newest page.
	case reset

	static func decode(_ data: Data) throws -> TranscriptUpdate {
		struct Body: Decodable {
			var reset: Bool?
			var entries: LossyEntries?
			var end: Int?
		}
		let body = try JSONDecoder().decode(Body.self, from: data)
		if body.reset == true { return .reset }
		guard let end = body.end else { throw APIError.badResponse("no end in a transcript update") }
		return .entries(body.entries?.entries ?? [], end: end)
	}
}

/// What the words in a transcript mean, as the browser reads them (`web/said.ts`).
enum TranscriptText {
	/// A "user" message that is not one you typed, as a one-line notice — or nil.
	///
	/// Claude Code writes background-task notifications, summaries of an earlier
	/// conversation, interruptions and shell output into the conversation as if you
	/// had said them. Counted over 40 transcripts on the Mac, those were ~420 against
	/// ~2,000 typed; drawn as yours they buried the messages you navigate by.
	static func inserted(_ text: String) -> String? {
		let t = String(text.drop { $0.isWhitespace })
		if t.hasPrefix("<task-notification>") {
			return "background task — " + short(tag("summary", in: t) ?? tag("status", in: t) ?? "finished")
		}
		if t.hasPrefix("This session is being continued") { return "earlier conversation summarized here" }
		if t.hasPrefix("[Request interrupted") { return "interrupted" }
		if t.hasPrefix("Caveat:") { return "note from Claude Code" }
		for out in ["local-command-stdout", "local-command-stderr", "bash-stdout", "bash-stderr"] where t.hasPrefix("<\(out)>") {
			let body = tag(out, in: t) ?? ""
			guard !body.isEmpty else { return "output (empty)" }
			return "output — " + short(body.split(whereSeparator: \.isWhitespace).joined(separator: " "))
		}
		return nil
	}

	/// A command you typed, the way you typed it, instead of the tags it is stored in.
	static func typed(_ text: String) -> String {
		let t = String(text.drop { $0.isWhitespace })
		if let cmd = tag("command-name", in: t) {
			let name = cmd.hasPrefix("/") ? cmd : "/" + cmd
			let args = tag("command-args", in: t) ?? ""
			return args.isEmpty ? name : "\(name) \(args)"
		}
		if let sh = tag("bash-input", in: t) { return "! " + sh }
		return text
	}

	/// A tool's name, short enough for a phone: `mcp__claude-in-chrome__javascript_tool`
	/// is 38 characters of mostly plumbing (`web/transcripttools.ts:61`).
	static func toolName(_ raw: String?) -> String {
		let raw = raw ?? "tool"
		var name = Substring(raw)
		if raw.hasPrefix("mcp__"), let sep = raw.dropFirst(5).range(of: "__") {
			name = raw[sep.upperBound...]
		}
		return name.replacingOccurrences(of: "_", with: " ")
	}

	private static func tag(_ name: String, in text: String) -> String? {
		guard let open = text.range(of: "<\(name)>"),
			let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex)
		else { return nil }
		let inner = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
		return inner.isEmpty ? nil : inner
	}

	private static func short(_ s: String) -> String { s.count > 140 ? s.prefix(140) + "…" : s }
}
