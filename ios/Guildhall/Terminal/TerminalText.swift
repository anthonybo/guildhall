import SwiftUI

/// A line's runs as one AttributedString, carrying each run's look — the native
/// `styledCell` (`web/cell.ts:41-57`), so every run is colored the same way whatever
/// mode the line is drawn in.
///
/// Size-independent on purpose: bold and italic are presentation intents, which Text
/// applies on top of whatever font the view sets. So the strings are built once per
/// screen change and not again when the width (and so the font size) changes.
enum TerminalText {
	/// Every line of a screen. The attributes of each style are built once per screen
	/// and shared by every run in it, rather than per run.
	static func attributed(_ lines: [TerminalLine], grid: TerminalGrid) -> [AttributedString] {
		var containers: [Int: AttributeContainer] = [:]
		for (id, style) in grid.styles { containers[id] = container(style, grid: grid) }
		return lines.map { line in
			var out = AttributedString()
			for run in line.runs {
				if let id = run.styleID, let c = containers[id] {
					out.append(AttributedString(run.text, attributes: c))
				} else {
					out.append(AttributedString(run.text))
				}
			}
			// An empty row still takes a line's height.
			return out.characters.isEmpty ? AttributedString(" ") : out
		}
	}

	static func container(_ style: TerminalStyle, grid: TerminalGrid) -> AttributeContainer {
		var c = AttributeContainer()
		let (fg, bg) = style.colors(in: grid)
		if style.invisible {
			c.foregroundColor = .clear
		} else if let fg {
			c.foregroundColor = fg.color.opacity(style.faint ? 0.7 : 1)
		} else if style.faint {
			c.foregroundColor = (grid.foreground?.color ?? Color.primary).opacity(0.7)
		}
		if let bg { c.backgroundColor = bg.color }
		var intent: InlinePresentationIntent = []
		if style.bold { intent.insert(.stronglyEmphasized) }
		if style.italic { intent.insert(.emphasized) }
		if !intent.isEmpty { c.inlinePresentationIntent = intent }
		if style.underline { c.underlineStyle = .single }
		if style.strikethrough { c.strikethroughStyle = .single }
		return c
	}
}

extension TerminalColor {
	var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }
}
