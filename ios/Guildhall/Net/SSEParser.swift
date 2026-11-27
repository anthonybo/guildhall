import Foundation

/// One thing read off an event stream.
enum SSEEvent: Equatable, Sendable {
	/// A dispatched message: its `data:` lines joined with "\n".
	case message(String)
	/// A `:` comment line. guildhall sends `: ping` every 25 s (API.md §2); it carries
	/// nothing but proves the connection is alive.
	case comment(String)
}

/// The Server-Sent Events wire format, fed bytes in whatever pieces they arrive.
///
/// Written out rather than built on `AsyncBytes.lines` because the blank line that
/// ends a message IS the protocol, and a line splitter that drops empty lines (or
/// holds the last one until the stream closes) loses exactly that. Bytes, not
/// characters, so a multi-byte character split across two network reads survives:
/// lines are only decoded as UTF-8 once whole.
struct SSEParser: Sendable {
	private var line: [UInt8] = []
	private var data: [String] = []
	private var hasData = false
	/// A `\r` was the last byte, so a `\n` right after it is the same line ending.
	private var afterCR = false

	/// The events completed by `bytes`. Anything incomplete is kept for the next call.
	mutating func feed<S: Sequence>(_ bytes: S) -> [SSEEvent] where S.Element == UInt8 {
		var out: [SSEEvent] = []
		for byte in bytes {
			if let event = feed(byte) { out.append(event) }
		}
		return out
	}

	/// One byte; returns the event it completed, if any.
	mutating func feed(_ byte: UInt8) -> SSEEvent? {
		switch byte {
		case 0x0A where afterCR:
			afterCR = false
			return nil
		case 0x0A, 0x0D:
			afterCR = byte == 0x0D
			return endLine()
		default:
			afterCR = false
			line.append(byte)
			return nil
		}
	}

	private mutating func endLine() -> SSEEvent? {
		defer { line.removeAll(keepingCapacity: true) }
		if line.isEmpty {
			// A blank line dispatches. With no data it is nothing (the spec's rule),
			// which is what the blank line after `: ping` is.
			guard hasData else { return nil }
			let message = data.joined(separator: "\n")
			data.removeAll()
			hasData = false
			return .message(message)
		}
		let text = String(decoding: line, as: UTF8.self)
		if text.hasPrefix(":") {
			return .comment(String(text.dropFirst()).trimmingCharacters(in: .whitespaces))
		}
		let field: Substring
		var value: Substring
		if let colon = text.firstIndex(of: ":") {
			field = text[..<colon]
			value = text[text.index(after: colon)...]
			if value.hasPrefix(" ") { value = value.dropFirst() }
		} else {
			field = Substring(text)
			value = ""
		}
		// guildhall sends only `data:` (no event, id or retry, API.md §2); other
		// fields are read past rather than refused, so a server that adds them works.
		if field == "data" {
			data.append(String(value))
			hasData = true
		}
		return nil
	}
}
