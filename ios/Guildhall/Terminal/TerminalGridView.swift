import SwiftUI

/// The screen itself: the grid drawn as one SwiftUI `Text` per line.
///
/// Text, not Core Text in a UIViewRepresentable, chosen by measurement: a new 200x60
/// screen costs 4-11 cpu-ms on the main thread to update (under 2 when only a couple
/// of rows changed), at most once per 2 s poll. Core Text draws 3-4x cheaper but
/// would have to rebuild wrapping, backgrounds, selection and VoiceOver. The full
/// table and how it was taken are in `TerminalRenderPerfTests`.
///
/// Colors are the server's, as given: the terminal's own background and default
/// foreground paint this view in light mode and dark alike, because they are part of
/// what the session shows (a diff's red and green are chosen against that background).
/// Only when the server sends no default colors does it fall back to the system's,
/// which follow light and dark mode.
struct TerminalGridView: View {
	let grid: TerminalGrid
	let preferWrapped: Bool
	/// Reported up so the screen offers Wrapped/Exact only when it would do something.
	@Binding var cramped: Bool
	/// The long-press menu's "Select Text": the screen shows the text sheet.
	var selectText: () -> Void = {}
	/// The links on the screen, reported up for the screen's menu as `cramped` is; this
	/// view's long-press menu reads them from here too, because the cache is filled during
	/// layout, after the menu has been built.
	var links: Binding<[URL]> = .constant([])
	/// Where a picture the screen draws is fetched from; nil draws only its name.
	var pictures: HistoryImages?
	/// Set while another pane is shown: a tap at (row, col) clicks that cell in it.
	var tapCell: ((Int, Int) -> Void)?
	/// Another pane (a backlog) is a TUI drawn from its top row, the rest of its rows blank:
	/// opened at the bottom like the chat, it showed only black until scrolled up.
	private var fromTop: Bool { tapCell != nil }

	@State private var atBottom = true
	@State private var cache = RenderCache()
	@Environment(\.dynamicTypeSize) private var typeSize

	/// Within this many points of the end counts as "at the bottom", as the browser
	/// does (`web/grid.ts:251`), so a pixel of overscroll does not stop following.
	private static let bottomSlack: CGFloat = 24

	var body: some View {
		GeometryReader { geo in
			let layout = TerminalLayout(columns: grid.columns, width: geo.size.width, preferWrapped: preferWrapped, readable: TerminalLayout.readableSize(UIContentSizeCategory(typeSize)))
			let lines = cache.lines(for: grid, wrapped: layout.wrapped)
			ScrollViewReader { proxy in
				ScrollView(layout.scrollsSideways ? [.vertical, .horizontal] : .vertical) {
					VStack(alignment: .leading, spacing: 0) {
						ForEach(lines) { line in
							row(line, layout: layout)
						}
						Color.clear
							.frame(height: 1)
							.id(Self.end)
							.onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).maxY } action: { maxY in
								atBottom = maxY <= geo.size.height + Self.bottomSlack
							}
					}
					.padding(.leading, 12 + layout.inset)
					.padding(.trailing, 12)
					.padding(.vertical, 8)
					// At least a screen tall, text at the bottom: a short screen sits on
					// the composer like the end of a conversation instead of hanging
					// from the top with the gap below it.
					.frame(maxWidth: layout.scrollsSideways ? nil : .infinity, minHeight: geo.size.height, alignment: fromTop ? .topLeading : .bottomLeading)
					// No `.textSelection`: on iOS it offers Copy for ONE line at a time,
					// which is not a way to copy a reply. The menu below and the text
					// sheet copy the screen.
				}
				.coordinateSpace(name: Self.space)
				.defaultScrollAnchor(fromTop ? .top : .bottom)
				// Dragging the screen down takes the keyboard with it, as in Messages.
				.scrollDismissesKeyboard(.interactively)
				// Follow new output only while already at the end. Read before layout, so
				// it is the position from before this screen grew.
				.onChange(of: grid) {
					if atBottom && !fromTop { proxy.scrollTo(Self.end, anchor: .bottom) }
				}
			}
			.onChange(of: layout.cramped, initial: true) { _, now in cramped = now }
			.onChange(of: cache.urls, initial: true) { _, now in links.wrappedValue = now }
		}
		.foregroundStyle(grid.foreground?.color ?? Color.primary)
		// Not under the navigation bar: there it put the system's dark title on the
		// terminal's dark background in light mode (seen in the first snapshot).
		.background(grid.background?.color ?? Color(uiColor: .systemBackground), ignoresSafeAreaEdges: [])
		.contextMenu {
			screenMenu
			LinkMenuItems(urls: links.wrappedValue)
		}
		.accessibilityIdentifier("terminal-grid")
	}

	@ViewBuilder private func row(_ line: TerminalLine, layout: TerminalLayout) -> some View {
		let drawn = TerminalLineView(line: line, layout: layout, foreground: grid.foreground, pictures: pictures)
		if let tapCell, !layout.wrapped {
			// Another pane, a TUI: a tap is a click at the cell under the finger. Only on the
			// true grid, where every row is one terminal row at one size, so the cell is a
			// division; reflowed text has no columns to map back to.
			drawn
				.contentShape(Rectangle())
				.onTapGesture { at in
					let col = Int(at.x / (layout.fontSize * TerminalLayout.advance))
					tapCell(line.id, min(max(0, col), grid.columns - 1))
				}
		} else if line.links.isEmpty {
			drawn
		} else {
			// A long press on a link is a request for that link: its own menu, Copy Link
			// first, which takes the press from the screen's menu below. The screen's menu
			// had them two levels down and was what came up instead ("I still cannot copy
			// links").
			drawn.contextMenu {
				LinkMenuItems(urls: line.links)
				screenMenu
			}
		}
	}

	@ViewBuilder private var screenMenu: some View {
		Button("Copy Screen", systemImage: "doc.on.doc") {
			UIPasteboard.general.string = TerminalLines.plainText(grid)
		}
		Button("Select Text", systemImage: "text.cursor", action: selectText)
	}

	private nonisolated static let end = "terminal-end"
	private nonisolated static let space = "terminal-scroll"
}

/// One drawn line. Internal, not private, so the render benchmark draws exactly this.
///
/// SwiftUI already skips rows whose line did not change: measured 0.6-1.5 cpu-ms to
/// update a screen where two rows changed, against 4-12 when every row did. Adding
/// `.equatable()` was measured too and changed nothing, so it is not here.
struct TerminalLineView: View {
	let line: TerminalLine
	let layout: TerminalLayout
	let foreground: TerminalColor?
	var pictures: HistoryImages?

	var body: some View {
		switch line.kind {
		case .picture(let name?) where pictures != nil:
			// The picture itself, as the browser draws it (`web/termimages.ts`): the screen
			// read carries only placeholder cells, so it is fetched by the name above it.
			// One that cannot be found says so under its name, as in the history.
			HistoryImageView(ref: name, caption: name, images: pictures!)
				.frame(maxWidth: layout.usable, alignment: .leading)
				.padding(.vertical, 4)
		case .thumbs(let ids):
			// No name to show: Claude Code prints none.
			HStack(alignment: .top, spacing: 6) {
				ForEach(ids, id: \.self) { TerminalThumb(ref: $0, images: pictures) }
			}
			.frame(maxWidth: layout.usable, alignment: .leading)
			.padding(.vertical, 4)
		case .text where layout.wrapped:
			text(size: layout.fontSize)
				.multilineTextAlignment(line.rightAligned ? .trailing : .leading)
				.fixedSize(horizontal: false, vertical: true)
				.frame(maxWidth: .infinity, alignment: line.rightAligned ? .trailing : .leading)
		case .text:
			text(size: layout.fontSize)
				.lineLimit(1)
				.fixedSize()
		case .fixed:
			oneRow(size: layout.fixedSize(used: line.used))
		case .rule:
			oneRow(size: layout.fontSize)
		case .picture(let name):
			Label(name ?? "picture", systemImage: "photo")
				.font(.system(size: max(11, layout.fontSize), design: .monospaced).italic())
				.lineLimit(1)
				.padding(.horizontal, 8)
				.padding(.vertical, 3)
				.overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.secondary.opacity(0.6)))
				.opacity(0.7)
				.padding(.vertical, 2)
				.accessibilityLabel("Picture \(name ?? "")")
		}
	}

	private var attributed: AttributedString { line.attributed ?? AttributedString(" ") }

	/// The line at `size`, with the browser's 1.25 line height made up as spacing.
	private func text(size: CGFloat) -> some View {
		let extra = TerminalLineView.extraLeading(size)
		return Text(attributed)
			.font(.system(size: size, design: .monospaced))
			.lineSpacing(extra)
			.padding(.vertical, extra / 2)
	}

	/// A row kept whole: one line, clipped at the screen's edge when even the floor
	/// size cannot fit it.
	private func oneRow(size: CGFloat) -> some View {
		text(size: size)
			.lineLimit(1)
			.fixedSize()
			.frame(width: layout.usable, alignment: .leading)
			.clipped()
	}

	static func extraLeading(_ size: CGFloat) -> CGFloat {
		let natural = UIFont.monospacedSystemFont(ofSize: size, weight: .regular).lineHeight
		return max(0, size * TerminalLayout.lineHeight - natural)
	}
}

/// The built lines and their attributed text, rebuilt only when the screen or the
/// mode changes — not when the view is re-evaluated for a scroll position or a
/// width change, which happens far more often.
///
/// A class held in @State so filling it during `body` does not count as a state
/// change.
@MainActor
final class RenderCache {
	private var key: (TerminalGrid, Bool)?
	private var value: [TerminalLine] = []
	/// The links in `value`, top to bottom.
	private(set) var urls: [URL] = []

	func lines(for grid: TerminalGrid, wrapped: Bool) -> [TerminalLine] {
		if let key, key.0 == grid, key.1 == wrapped { return value }
		(value, urls) = TerminalRender.render(grid, wrapped: wrapped)
		key = (grid, wrapped)
		return value
	}
}

/// Lines with their attributed text attached, links marked: what the view draws.
enum TerminalRender {
	static func lines(_ grid: TerminalGrid, wrapped: Bool) -> [TerminalLine] { render(grid, wrapped: wrapped).lines }

	static func render(_ grid: TerminalGrid, wrapped: Bool) -> (lines: [TerminalLine], urls: [URL]) {
		var lines = TerminalLines.build(grid, wrapped: wrapped)
		for (i, a) in TerminalText.attributed(lines, grid: grid).enumerated() { lines[i].attributed = a }
		let marks = TerminalLinks.marks(lines, columns: grid.columns)
		TerminalLinks.apply(marks, to: &lines)
		return (lines, TerminalLinks.urls(marks))
	}
}
