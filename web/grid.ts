/**
 * Drawing a terminal's screen into the page, at a size you can actually read.
 *
 * Split out of terminal.ts, which had grown past the length this repository
 * allows and was doing two unrelated jobs: talking to the machine, and turning a
 * grid of styled cells into DOM. This is the second one and nothing else — it
 * touches no network, holds no session, and can be reasoned about on its own.
 *
 * Spans carry a row, a column and a style id, so this PLACES them rather than
 * concatenating them — which is what makes a status bar or a progress gauge land
 * where the terminal put it instead of drifting. Gaps between spans are padded
 * with spaces, because a terminal row is a fixed number of cells and a missing
 * one shifts everything after it.
 */
import { type Grid, type Span, fill, styledCell } from './cell.ts'
import { fitLine } from './gridfit.ts'
import { enlargeOnTap } from './lightbox.ts'
import { besideEachOther } from './beside.ts'
import { FRAME, type Picture, pictures } from './picture.ts'
import { type Line, reflow as reflowLines } from './reflow.ts'

export type { Grid }

/**
 * Draw the grid.
 *
 * Spans carry a row, a column and a style id, so this places them rather than
 * concatenating them — which is what makes a status bar or a progress gauge land
 * where the terminal put it instead of drifting. Gaps between spans are padded
 * with spaces, because a terminal row is a fixed number of cells and a missing
 * one shifts everything after it.
 */
/**
 * Width of one character as a fraction of the font size, measured once.
 *
 * Cached because it cannot change without the font changing, and measuring it
 * forces a layout — which is not something to do twice a second behind a poll.
 */
/**
 * There is no cap on type size, and that is a decision rather than an oversight.
 *
 * The grid is sized so the columns span the panel exactly — a wide grid shrinks to
 * fit, a narrow one grows to fill, and both end up using the whole width they were
 * given. Every value tried here failed the same way, because a cap on size is also
 * a cap on how much width the text can cover:
 *
 * | cap | what happened |
 * |-----|---------------|
 * | 15  | 70 columns covered 632px of a 1400px panel — "super narrow" |
 * | 32  | still short of the edge on a wide monitor — "zoomed in but still not full width" |
 * | 16  | panel finally full width, text bunched at the left — "all the text is on the far left" |
 *
 * These terminals are genuinely different widths — measured from the ptys, most
 * panes here are 193 columns, one is 79, and the one that kept being reported is
 * **70**. Nothing can give a 70-column terminal more columns; the only way its
 * text reaches the right-hand edge is by drawing each character bigger. Wanting
 * the text to span the window means wanting exactly that, so this now does it
 * instead of stopping just short and looking broken.
 *
 * And uncapped was worse than either — "insanely zoomed in", 42px for 70 columns
 * on a wide window, which is the arithmetic working correctly and the result being
 * unusable.
 *
 * **The premise was wrong.** Making a narrow terminal *span* like a wide one is not
 * possible, because the columns to fill it do not exist; the only lever is
 * character size, and every setting of it trades one complaint for the other. What
 * makes panes look like each other is rendering at the SAME SIZE, not covering the
 * same width — 15 here is within a pixel or two of what the 193-column panes land
 * on, so the characters match and the narrow one is simply narrower.
 *
 * Which it is. Measured: this window is 1552px split three ways, and the pane in
 * question is 566px of it. That is a fact about the desk, not the browser, and the
 * real fix for it is `pane.resize` on the cmux side.
 */
const COMFORTABLE = 15

/**
 * Smallest type this will shrink to before it gives up and scrolls sideways.
 *
 * A 193-column screen on a 390px phone wants about 3px to fit, which is not small
 * type so much as a texture; past the floor, scrolling is the better trade
 * because you can at least reach the words.
 *
 * 8 rather than 9 because a 70-column screen needs 8.68px to fit that same phone,
 * and a floor that rounded that up would make the common case scroll to save four
 * per cent of nothing.
 */
const LEGIBLE = 8

/**
 * Type size once the grid has been given up on and the rows are reflowed.
 *
 * No longer tied to the column count — the lines are wrapping anyway — so this is
 * just a readable size on a phone. 12px puts about 50 characters on a 390px
 * screen, which is a comfortable measure for prose.
 */
const READABLE = 12

/** The screen's own horizontal padding (px-3 both sides), which is not grid. */
const PAD = 24

/**
 * Smallest a drawn row is shrunk to so that it fits whole. Below this it is clipped at
 * the right edge instead — a status bar losing its last few cells reads better than
 * one at a size nobody can read.
 */
const FIXED_MIN = 6.5

/**
 * A row that is a drawing: two or more box-drawing or block characters (U+2500-U+259F)
 * — a box's border or its sides, a progress meter. Reflowing one breaks it, because its
 * meaning is in the columns. One alone is usually a tree marker in front of prose
 * ("└ Tip: …"), which should still wrap.
 */
export const drawn = (text: string) => (text.match(/[─-▟]/g)?.length ?? 0) >= 2

/**
 * The terminal cell under a point on the drawn screen, or null if it is not on one.
 *
 * The row is the line's. The column comes from the caret: the run of text under the
 * finger knows the terminal column it starts at (`data-col`), plus how far into it the
 * point is. That holds whether the row is drawn exactly, reflowed, or shrunk to fit,
 * where measuring x against a character width would not. Off the end of a row's text
 * the column is extrapolated from the last run, so a tap on a box's blank interior
 * still lands inside the box.
 */
export function cellAt(pre: HTMLElement, x: number, y: number): { row: number; col: number } | null {
	const line = (document.elementFromPoint(x, y) as HTMLElement | null)?.closest<HTMLElement>('[data-row]')
	if (!line || !pre.contains(line)) return null
	const row = Number(line.dataset.row)
	const doc = document as Document & { caretPositionFromPoint?: (x: number, y: number) => { offsetNode: Node; offset: number } | null }
	let node: Node | null = null
	let offset = 0
	if (doc.caretPositionFromPoint) {
		const p = doc.caretPositionFromPoint(x, y)
		if (p) ({ offsetNode: node, offset } = p)
	} else if (document.caretRangeFromPoint) {
		const r = document.caretRangeFromPoint(x, y)
		if (r) ({ startContainer: node, startOffset: offset } = r)
	}
	const cell = node && line.contains(node) ? (node.nodeType === 1 ? (node as HTMLElement) : node.parentElement)?.closest<HTMLElement>('[data-col]') : null
	// The caret is the nearest gap BETWEEN characters, so a tap on the right half of
	// one comes back after it — measured one column too far. The character is the one
	// whose box holds the point, which is the one before the caret when that is true.
	if (node && node.nodeType === 3 && offset > 0) {
		const r = document.createRange()
		r.setStart(node, offset - 1)
		r.setEnd(node, offset)
		const b = r.getBoundingClientRect()
		if (x >= b.left && x < b.right) offset -= 1
	}
	if (cell) {
		// Characters before the caret within this run, counted by code point as the grid is.
		let before = 0
		const walk = document.createTreeWalker(cell, NodeFilter.SHOW_TEXT)
		for (let t = walk.nextNode(); t; t = walk.nextNode()) {
			if (t === node) {
				before += [...(t.textContent ?? '').slice(0, offset)].length
				break
			}
			before += [...(t.textContent ?? '')].length
		}
		return { row, col: Number(cell.dataset.col) + before }
	}
	// Between runs or past the last one: measure from the nearest run on the left.
	const runs = [...line.querySelectorAll<HTMLElement>('[data-col]')]
	const left = runs.filter((c) => c.getBoundingClientRect().left <= x).pop()
	if (!left) return { row, col: 0 }
	const rect = left.getBoundingClientRect()
	const chars = [...(left.textContent ?? '')].length || 1
	const width = rect.width / chars
	return { row, col: Number(left.dataset.col) + Math.max(0, Math.floor((x - rect.left) / (width || 1))) }
}

/** One non-space character repeated a long way: a divider, not words. */
const RULE = /^(\S)\1{7,}$/

let ratio = 0
function advanceRatio(host: HTMLElement) {
	if (ratio) return ratio
	const probe = document.createElement('span')
	probe.style.cssText = 'position:absolute;visibility:hidden;white-space:pre;font-size:100px'
	probe.textContent = 'M'.repeat(100)
	host.append(probe)
	const w = probe.getBoundingClientRect().width
	probe.remove()
	// 100 chars at 100px, so the raw width is already the ratio x 10000
	ratio = w > 0 ? w / 10000 : 0.6
	return ratio
}

/**
 * Draw `g` into `pre`, sizing its type to the space it has.
 *
 * Returns whether the grid was too wide to fit legibly, which is the one thing
 * the caller needs back: it is the same test that decides between the two draw
 * modes, so the Wrapped/Exact control appears from the measurement rather than
 * from a breakpoint that only approximates it — a desktop window dragged narrow
 * enough gets the control too. Returned rather than reached for through
 * `getElementById`, so this module never has to know what the caller called it.
 */
/**
 * A picture the terminal draws, in place of the placeholder cells it covers — see
 * picture.ts. The image itself when it has arrived; until then, or when it cannot be
 * found, a dim label naming it, never the unexplained hole the placeholders painted as.
 *
 * Exact, it takes the block's real cells, so every row below stays where the terminal
 * put it. Wrapped, it is fitted to the width with the block's proportions, centered the
 * way the preview is centered on the Mac.
 */
/** Which file each picture on screen was, by its image id (the color of its cells), so a
 *  picture whose name line has scrolled off the top is still recognized. */
const seenAs = new Map<string, string>()

function drawPicture(p: Picture, url: string | null, cell: number, lineH: number, reflow: boolean) {
	const line = document.createElement('div')
	line.dataset.row = String(p.top)
	if (!url) {
		const label = document.createElement('span')
		label.dataset.col = String(p.left)
		label.style.cssText = 'opacity:0.6;font-style:italic'
		label.textContent = `${' '.repeat(reflow ? 0 : p.left)}[picture${p.name ? `: ${p.name}` : ''}]`
		line.append(label)
		// Exact, the label keeps the rows the picture covers. As one line it pulled everything
		// below it up, and the screen ended short of the panel with a blank band under it (B-49).
		if (!reflow) line.style.cssText = `height:${((p.bottom - p.top + 1) * lineH).toFixed(1)}px;overflow:hidden`
		return line
	}
	const cols = p.right - p.left + 1
	const rows = p.bottom - p.top + 1
	const img = document.createElement('img')
	img.alt = p.name ?? 'picture'
	img.src = url
	// Wrapped, at its own proportions: rows no longer line up with the terminal anyway, and
	// a picture half scrolled off the top covers only a few rows — squeezed into those it
	// came out a thumbnail (measured: 396 by 50px for a 1440 by 800 screenshot).
	img.style.cssText = reflow
		? `display:block;width:100%;max-width:${(cols * cell).toFixed(1)}px;height:auto;margin-inline:auto`
		: `display:block;width:${(cols * cell).toFixed(1)}px;height:${(rows * lineH).toFixed(1)}px;object-fit:contain;margin-left:${(p.left * cell).toFixed(1)}px`
	// Tap to see it full screen, in place — see lightbox.ts. Still a real link, so a
	// long-press can open it in a tab.
	const open = document.createElement('a')
	open.href = url
	open.target = '_blank'
	open.rel = 'noopener'
	open.append(img)
	enlargeOnTap(open, p.name ?? 'picture')
	line.append(open)
	return line
}

export function paint(pre: HTMLElement, g: Grid, wrap: boolean, picture: (name: string) => string | null = () => null, fit = false): boolean {
	const atBottom = pre.scrollTop + pre.clientHeight >= pre.scrollHeight - 24
	const byId = new Map(g.styles.map((st) => [st.id, st]))
	const rows = new Map<number, Span[]>()
	for (const sp of g.row_spans) {
		const list = rows.get(sp.row) ?? []
		list.push(sp)
		rows.set(sp.row, list)
	}
	pre.style.background = g.terminal_background ?? 'transparent'
	pre.style.color = g.terminal_foreground ?? 'inherit'
	// Fit the real column count to the real width. A terminal is only legible as a
	// whole, so the type is sized to the grid rather than the grid to the type.
	//
	// The ratio is measured, not assumed: it varies by platform and by which font
	// in the stack actually resolved, and getting it wrong either overflows the
	// screen or leaves it in a pool of dead space. On this Mac the stack lands on
	// ui-monospace at 0.602.
	//
	// Shrink to fit AND magnify to fill: the columns span the panel exactly, whatever
	// the grid. These terminals run 42 to 193 columns depending on how the panes are
	// split, so the same instruction sizes a 193-column screen down to 12px and a
	// 70-column one up past 30 — both of them ending at the right-hand edge.
	//
	// The rule used to be shrink-only, on the argument that magnifying is "not full
	// width so much as zoomed in — the columns to fill it do not exist". The columns
	// still do not exist, and that argument is still true; it just loses to the fact
	// that a terminal stopping halfway across its own window looks broken, and was
	// reported as broken every single time it was seen.
	//
	// The panel keeps the full width it was given, always.
	//
	// It used to be narrowed to whatever the grid needed, on the argument that "a
	// terminal window that is the size of its terminal reads as deliberate". It does
	// not. A 70-column session sat at 659px beside a 193-column one filling 1400,
	// and read as broken every time it was seen — the panel is the window, and one
	// window at half the width of the next looks like a fault in the window, not a
	// fact about its contents.
	const advance = advanceRatio(pre)
	const usable = Math.max(200, pre.clientWidth - PAD)
	const exact = Math.min(COMFORTABLE, usable / (g.columns * advance))
	// Reflow whenever the true grid would be SMALLER TO READ than the reflowed one,
	// not merely when it fails to fit.
	//
	// This compared against LEGIBLE (8px), and the effect was backwards: a narrow
	// grid squeaked over the line and stayed exact at tiny type, while a wide one
	// fell under it and was bumped to READABLE. Measured on a 390px phone — a
	// 70-column session rendered at 8.69px while 99- and 193-column sessions beside
	// it rendered at 12px. The narrowest terminal had the smallest text.
	//
	// The old floor was chosen deliberately, and the note said why: 8 rather than 9
	// so a 70-column screen would not wrap "to save four per cent of nothing". That
	// weighed wrapping against fitting and never against SIZE — wrapping was not
	// costing four per cent, it was worth 3.3px, nearly forty per cent bigger.
	//
	// So the test is which one you can actually read. Anything that cannot reach
	// READABLE as a true grid is better off reflowed at READABLE; anything that can
	// keeps its alignment, which is worth having when it is legible anyway.
	const cramped = exact < READABLE
	const reflow = wrap && cramped
	const size = reflow ? READABLE : Math.max(LEGIBLE, exact)
	// The opposite case: a grid NARROWER than the panel. Bigger type cannot fill the width
	// (see COMFORTABLE), so the prose the pane only broke for width is joined back up and
	// wrapped at the panel's width instead — see reflow.ts. Only when asked (`fit`: the
	// session's own pane, on a desktop), in Wrapped mode, and when there is real room to
	// gain: a fifth more width than the grid needs at this size.
	const lines = fit && wrap && !cramped && usable > g.columns * advance * size * 1.2 ? reflowLines(g) : null
	pre.style.fontSize = `${size.toFixed(2)}px`
	pre.style.lineHeight = '1.25'
	// Centre a grid that does not fill its panel, by padding rather than by
	// `text-align` — every line has to shift by the SAME amount or the columns stop
	// lining up, which is the one thing a terminal cannot lose.
	//
	// The panel stays full width regardless; this only moves the text inside it.
	// Left-aligned in a wide panel it reads as having fallen to one side, which is
	// how it was reported: "all the text is on the far left".
	// Not when lines are joined: the prose then reaches the right edge, and the rows kept
	// exact (code, boxes, the status bar) start at the same left edge it does.
	const slack = reflow || lines ? 0 : Math.max(0, usable - g.columns * advance * size)
	pre.style.paddingInline = `${(12 + slack / 2).toFixed(1)}px`
	pre.style.whiteSpace = reflow ? 'pre-wrap' : 'pre'
	// Reflowed means it fits: nothing in it may scroll sideways. Reported on an iPhone as
	// the whole session screen sliding left, cut off, with a horizontal scrollbar. The
	// cause measured in Chrome: diff lines end in runs of trailing spaces on a coloured
	// background, and those runs hang past the edge — to 496px in a 430px box. Chrome
	// does not let hanging spaces scroll the box; Safari evidently does. Trimmed below
	// as well, but this is the guarantee. The exact grid still scrolls, which is its point.
	pre.style.overflowX = reflow ? 'hidden' : ''
	// break-word, not break-all: a wrapped path or a long token should move whole
	// rather than be sliced mid-word wherever the edge happens to fall
	pre.style.overflowWrap = reflow ? 'break-word' : ''
	// No height is set here. The panel is a flex column at every width and `flex-1`
	// gives the screen exactly the space between the bar and the input — see the
	// #terminal comment in index.html for the window-derived height this replaced.
	const out: HTMLElement[] = []
	// Rows that are drawn, not written, keep their columns even when reflowing — see
	// `drawn`. Everything below the last full-width rule is the status bar.
	const textOf = (r: number) => (rows.get(r) ?? []).map((sp) => sp.text).join('')
	let footer = g.rows
	for (let r = g.rows - 1; r >= 0; r--) {
		// A rule may carry words after it: Qwen Code writes its mode into the input box's
		// lower border ("──────── YOLO mode (tab to cycle) ──"). Counted only as plain rules,
		// the box's TOP rule was the last one, so the input row and that border were laid
		// out as status pieces (B-38).
		if (/^\s*─{20,}/.test(textOf(r))) {
			footer = r + 1
			break
		}
	}
	const shown = pictures(g.row_spans, g.rows)
	// The status bar, in joined-lines mode, as pieces side by side across the width. Claude
	// Code stacks its parts — model, context, usage meters, mode — one per row because the
	// pane is narrow; a wide terminal puts them on one or two rows. Each row is kept whole,
	// so a meter stays beside its number, and they flow like words.
	const status = lines ? document.createElement('div') : null
	if (status) status.style.cssText = 'display:flex;flex-wrap:wrap;column-gap:4ch;align-items:baseline'
	// Joined lines are drawn once, at their first row; their other rows are them.
	const joinedAt = new Map<number, Line>()
	const within = new Set<number>()
	for (const l of lines ?? []) {
		if (l.fixed || l.rows.length < 2) continue
		joinedAt.set(l.rows[0]!, l)
		for (const r of l.rows.slice(1)) within.add(r)
	}
	for (let r = 0; r < g.rows; r++) {
		if (within.has(r)) continue
		const joined = joinedAt.get(r)
		if (joined) {
			out.push(fitLine(joined, byId, g))
			continue
		}
		const beside = shown.filter((p) => r >= p.top && r <= p.bottom)
		// Wrapped, the frame round thumbnails goes: its sides are the pictures' own rows.
		if (reflow && FRAME.test(textOf(r)) && shown.some((p) => p.top === r + 1 || p.bottom === r - 1)) continue
		const pic = beside[0]
		if (pic) {
			// One element for the whole block, at its first row; the rest of its rows are it.
			if (r === pic.top) {
				out.push(besideEachOther(beside.map((p) => {
					const id = byId.get(p.style)?.foreground
					if (p.name && id) seenAs.set(id, p.name)
					const name = p.name ?? (id ? seenAs.get(id) : undefined)
					const url = name ? picture(name) : id ? picture(id.toUpperCase()) : null
					return drawPicture({ ...p, name: name ?? null }, url, advance * size, 1.25 * size, reflow)
				}), reflow, (pic.bottom - pic.top + 1) * 1.25 * size))
			}
			continue
		}
		const line = document.createElement('div')
		line.dataset.row = String(r)
		const spans = (rows.get(r) ?? []).sort((a, b) => a.column - b.column)
		const fixed = reflow && (r >= footer || drawn(textOf(r)))
		if (fixed) {
			// Its own size, just small enough for the row's real width to fit — so a box
			// stays a box and a meter stays beside its number. Measured on a phone: wrapped,
			// the Agents box broke into misaligned fragments and "Effort" and the usage bars
			// were each split from what they label.
			const used = Math.max(1, ...spans.map((sp) => sp.column + [...sp.text.trimEnd()].length))
			const fit = Math.max(FIXED_MIN, Math.min(READABLE, usable / (used * advance)))
			line.style.cssText = `font-size:${fit.toFixed(2)}px;white-space:pre;overflow:hidden`
		}
		// Text the terminal pushed to the right with a run of spaces ("✔ Update installed ·
		// Restart to update"). Reflowed, the run is kept and shoves the words into a wrap,
		// so it is dropped and the row right-aligned instead — where the terminal put it.
		const indent = textOf(r).length - textOf(r).trimStart().length
		// AND it reaches the right edge, which is what right-aligned means: a deeply
		// indented line of code starts far in too, but stops wherever its code stops.
		const reach = Math.max(0, ...spans.map((sp) => sp.column + [...sp.text.trimEnd()].length))
		// Joined-lines mode too: the panel is wider than the grid, so a hint the terminal
		// put against its right edge ("✔ Update installed") goes against the panel's.
		const right = ((reflow && !fixed) || lines !== null) && textOf(r).trim() !== '' && indent >= g.columns / 3 && reach >= g.columns - 3
		if (right) line.style.textAlign = 'right'
		let col = 0
		let first = true
		// The last run with anything visible in it; spaces after it are not drawn reflowed.
		let lastSeen = -1
		spans.forEach((sp, i) => {
			if (sp.text.trim()) lastSeen = i
		})
		for (const [i, sp] of spans.entries()) {
			if (reflow && !fixed && i > lastSeen) break
			// Column gaps place a span where the terminal put it. Reflowed, they place
			// nothing — the row is no longer a row — and a status bar's 40-space gaps
			// would wrap into blank lines, so they collapse to a readable separation.
			if (sp.column > col && !(right && first)) line.append(reflow && !fixed ? '  '.slice(0, Math.min(2, sp.column - col)) : ' '.repeat(sp.column - col))
			const cell = styledCell(byId.get(sp.style_id), g, sp.column)
			// A divider is one character repeated across the whole terminal, and
			// reflowed it becomes four wrapped lines of dashes where the terminal drew
			// one — so a rule is clipped to the width instead of wrapped. It reads as
			// the line it was meant to be, and costs one row rather than four.
			if (reflow && !fixed && RULE.test(sp.text)) cell.style.cssText += ';display:inline-block;width:100%;white-space:nowrap;overflow:hidden;vertical-align:bottom'
			// In joined-lines mode a rule goes the other way, out to the panel's full width, so
			// the input box's lines frame the width the text now uses. Drawn as a border: the
			// terminal only gave it 47 dashes, and a wider box around them is still 47 long.
			const ruled = lines !== null && /^─+$/.test(sp.text.trim()) && [...sp.text.trim()].length >= 20
			// A rule with words on its row (Qwen's lower border) takes the width the words
			// leave, not all of it: at 100% the words were pushed off the row and drawn over
			// whatever came next (B-38, the owner's screenshot).
			const labeled = ruled && textOf(r).replace(/─/g, '').trim() !== ''
			if (labeled) {
				// The gap stands in for the spaces around the words: a flex row drops them.
				line.style.cssText += ';display:flex;align-items:center;column-gap:1ch'
				cell.style.cssText += ';flex:1;height:0;border-top:1px solid currentColor'
			} else if (ruled) cell.style.cssText += ';display:inline-block;width:100%;height:0;vertical-align:middle;border-top:1px solid currentColor'
			// nodes, never innerHTML: this is whatever the terminal is showing, and it
			// must not be able to become markup
			// Until the first visible character of a right-aligned row, its spaces are padding.
			// Reflowed, a row ends at its last visible character: trailing spaces are layout
			// for a fixed grid, and wrapped they hang off the right edge (see overflowX above).
			const tail = reflow && !fixed && i === lastSeen
			const lead = right && first ? sp.text.trimStart() : sp.text
			const text = tail ? lead.trimEnd() : lead
			if (text) first = false
			if (!ruled) fill(cell, text)
			line.append(cell)
			col = sp.column + [...sp.text].length
		}
		if (!spans.length) line.append('\u00a0')
		if (status && r >= footer) {
			// Each row whole, beside the others \u2014 see `status` below. A blank one is spacing
			// for a narrow pane and nothing here.
			// Never shrunk: a flex item is allowed to by default, and the meters were squeezed
			// into each other ("4… 0.0%"), measured.
			line.style.flex = 'none'
			if (textOf(r).trim()) status.append(line)
			continue
		}
		out.push(line)
	}
	if (status?.childElementCount) out.push(status)
	pre.replaceChildren(...out)
	if (atBottom) pre.scrollTop = pre.scrollHeight
	// Either way the Wrapped/Exact button now does something, so it shows.
	return cramped || lines !== null
}

