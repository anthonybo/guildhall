import UIKit

/// How big to draw the grid, and whether to reflow it — the browser's phone rules
/// (`web/grid.ts` `paint()`), with its measured constants.
///
/// The browser on a phone never asks the Mac to resize the terminal (`/api/fit` is
/// desktop-only, `web/termfit.ts:74-78`); it fits locally:
///
/// - The true grid is sized so its columns span the width, capped at 15pt.
/// - If that would come out under 12pt — every Claude Code pane on a phone: a
///   100-column pane on a 390pt phone is about 6pt — the rows are reflowed at 12pt
///   instead ("Wrapped"), because what you open the screen for is reading what the
///   session said. Boxes, meters and the status bar stay whole, each row shrunk on
///   its own to fit (floor 6.5pt).
/// - "Exact" keeps the true grid at no less than 8pt and scrolls sideways past that.
struct TerminalLayout: Equatable {
	/// Cap on the true grid's size (`COMFORTABLE`). Within a pixel or two of where a
	/// 193-column pane lands on a desktop, so panes look alike.
	static let comfortable: CGFloat = 15
	/// Smallest the true grid shrinks to before scrolling sideways (`LEGIBLE`). 8 so a
	/// 70-column screen, which needs 8.68 to fit a 390 phone, does not scroll.
	static let legible: CGFloat = 8
	/// Reflowed text size (`READABLE`): about 50 characters on a 390 screen, a
	/// comfortable measure for prose. The browser's number, and the default here; the
	/// screen passes the person's Dynamic Type size instead (`readableSize`).
	static let readable: CGFloat = 12
	/// Smallest a fixed row is shrunk to; below it the row is clipped at the right
	/// (`FIXED_MIN`) — a status bar losing its last cells reads better than one at a
	/// size nobody can read.
	static let fixedMin: CGFloat = 6.5
	/// Horizontal padding, 12 each side (the browser's `px-3`).
	static let pad: CGFloat = 24
	/// Line height as a multiple of the font size (the browser's `line-height: 1.25`).
	static let lineHeight: CGFloat = 1.25

	/// One cell's width as a fraction of the font size, measured once from the font
	/// this draws with rather than assumed. SF Mono is 0.6 (the browser measured 0.602
	/// for ui-monospace on the Mac).
	static let advance: CGFloat = {
		let font = UIFont.monospacedSystemFont(ofSize: 100, weight: .regular)
		let w = ("M" as NSString).size(withAttributes: [.font: font]).width
		return w > 0 ? w / 100 : 0.6
	}()

	var fontSize: CGFloat
	/// Rows are reflowed at the width.
	var wrapped: Bool
	/// The true grid would draw under `readable`: the Wrapped/Exact choice does
	/// something, so the control is offered (`web/grid.ts` returns this as `cramped`).
	var cramped: Bool
	/// Leading padding that centers a grid narrower than the screen. Padding, not
	/// alignment: every row has to shift by the same amount or the columns stop
	/// lining up.
	var inset: CGFloat
	/// The exact grid is wider than the screen and scrolls sideways.
	var scrollsSideways: Bool
	var usable: CGFloat
	/// The size reflowed text is drawn at, and the most a fixed row grows to.
	var readable: CGFloat

	init(columns: Int, width: CGFloat, preferWrapped: Bool, readable: CGFloat = TerminalLayout.readable, advance: CGFloat = TerminalLayout.advance) {
		let cols = CGFloat(max(1, columns))
		usable = max(200, width - Self.pad)
		self.readable = readable
		let exact = min(Self.comfortable, usable / (cols * advance))
		cramped = exact < readable
		wrapped = preferWrapped && cramped
		fontSize = wrapped ? readable : max(Self.legible, exact)
		let gridWidth = cols * advance * fontSize
		inset = wrapped ? 0 : max(0, usable - gridWidth) / 2
		scrollsSideways = !wrapped && gridWidth > usable + 0.5
	}

	/// The size a fixed row is drawn at in wrapped mode: just small enough for the
	/// cells it uses to fit, between `fixedMin` and `readable`.
	func fixedSize(used: Int, advance: CGFloat = TerminalLayout.advance) -> CGFloat {
		max(Self.fixedMin, min(readable, usable / (CGFloat(max(1, used)) * advance)))
	}

	/// Reflowed text at the person's text size: the footnote style's point size, drawn
	/// monospaced. 13 at the default size against the browser's fixed 12, which the
	/// first phone build used and read as small on a phone, and it grows with the
	/// person's text size as the rest of the app does.
	/// Capped at 24: past it a 390pt screen holds about 25 cells a line and a reply
	/// stops reading as text.
	static func readableSize(_ category: UIContentSizeCategory) -> CGFloat {
		let traits = UITraitCollection(preferredContentSizeCategory: category)
		return min(24, UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits).pointSize)
	}
}
