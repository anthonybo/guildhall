/**
 * A screen of ANSI text turned into cmux's `render_grid`, the one shape both clients draw.
 *
 * Why convert rather than teach the clients ANSI: the browser (web/cell.ts, web/grid.ts) and
 * the iPhone (TerminalGrid.swift) each already place styled spans by row and column, and a
 * second renderer per client per host is the duplication `host.ts` exists to prevent. A host
 * that can only hand back escape-coded text (herdr's `pane read --ansi`) comes through here.
 *
 * Pure: no I/O, no clock. Measured input it was written against, from herdr 0.9.5's
 * `pane read --source visible --ansi` on a Claude Code pane: one line per terminal row joined
 * by `\r\n`, trailing blanks already trimmed, every row opening with `ESC[0m`, colors as
 * 24-bit `38;2;r;g;b` and 256-color `38;5;n` — even the basic red arrives as `38;5;1`, not
 * `31` — plus `1` bold, `2` faint, `7` inverse. Tabs arrive already expanded to spaces.
 *
 * Columns count CELLS, as a terminal does: 你 or 😀 takes two, a combining accent none. That
 * is what keeps a span after a wide character starting where the terminal drew it.
 */

export type GridStyle = {
	id: number
	foreground?: string
	background?: string
	bold?: boolean
	faint?: boolean
	italic?: boolean
	underline?: boolean
	strikethrough?: boolean
	inverse?: boolean
	invisible?: boolean
}
export type GridSpan = { row: number; column: number; style_id: number; text: string }
export type RenderGrid = {
	rows: number
	columns: number
	styles: GridStyle[]
	row_spans: GridSpan[]
	terminal_foreground?: string
	terminal_background?: string
}

export type GridOptions = {
	/** The terminal's height. Fewer lines than this are blank rows; more keep the LAST ones,
	 *  because the bottom of a screen (the prompt, the input box) is the part that matters. */
	rows?: number
	/** The terminal's width. Raised to the widest line if a line is wider: a grid narrower
	 *  than its own text would make the clients clip it. */
	columns?: number
	foreground?: string
	background?: string
}

/** xterm's default 16 colors. A host that reads ANSI cannot ask the terminal for its theme,
 *  so the palette indices map to the colors most terminals ship with. */
const BASE16 = [
	'#000000', '#cd0000', '#00cd00', '#cdcd00', '#0000ee', '#cd00cd', '#00cdcd', '#e5e5e5',
	'#7f7f7f', '#ff0000', '#00ff00', '#ffff00', '#5c5cff', '#ff00ff', '#00ffff', '#ffffff',
]
const CUBE = [0, 95, 135, 175, 215, 255]
const hex2 = (n: number) => Math.max(0, Math.min(255, n | 0)).toString(16).padStart(2, '0')
const rgb = (r: number, g: number, b: number) => `#${hex2(r)}${hex2(g)}${hex2(b)}`

/** A 256-color palette index as `#rrggbb`: the 16 base colors, the 6×6×6 cube, the 24 grays. */
export function color256(n: number): string | undefined {
	if (!Number.isInteger(n) || n < 0 || n > 255) return undefined
	if (n < 16) return BASE16[n]
	if (n < 232) {
		const i = n - 16
		return rgb(CUBE[Math.floor(i / 36)], CUBE[Math.floor(i / 6) % 6], CUBE[i % 6])
	}
	const v = 8 + (n - 232) * 10
	return rgb(v, v, v)
}

/** Defaults when the caller knows nothing better: xterm's own foreground on black. */
export const DEFAULT_FOREGROUND = '#e5e5e5'
export const DEFAULT_BACKGROUND = '#000000'

// --- cell width ---------------------------------------------------------------------------

/** East Asian Wide and Fullwidth blocks (Unicode's EastAsianWidth W/F), coarsely: the
 *  ranges a terminal draws two cells wide. Emoji are caught separately below. */
const WIDE: [number, number][] = [
	[0x1100, 0x115f], [0x231a, 0x231b], [0x2329, 0x232a], [0x2e80, 0x303e], [0x3041, 0x33ff],
	[0x3400, 0x4dbf], [0x4e00, 0x9fff], [0xa000, 0xa4cf], [0xa960, 0xa97f], [0xac00, 0xd7a3],
	[0xf900, 0xfaff], [0xfe10, 0xfe19], [0xfe30, 0xfe6f], [0xff00, 0xff60], [0xffe0, 0xffe6],
	[0x1f300, 0x1f64f], [0x1f900, 0x1f9ff], [0x20000, 0x3fffd],
]
const EMOJI = /\p{Emoji_Presentation}/u
/** Takes no cell of its own: combining marks, joiners, variation selectors, format chars. */
const ZERO = /[\p{Mn}\p{Me}\p{Cf}​-‏︀-️]/u

/** How many cells one code point takes: 0, 1 or 2. */
export function cellWidth(cp: number): 0 | 1 | 2 {
	if (cp < 0x300) return cp < 0x20 || (cp >= 0x7f && cp < 0xa0) ? 0 : 1
	const ch = String.fromCodePoint(cp)
	if (ZERO.test(ch)) return 0
	for (const [lo, hi] of WIDE) if (cp >= lo && cp <= hi) return 2
	return EMOJI.test(ch) ? 2 : 1
}

/** Could be drawn as an emoji, though text by default (❤ ☺ ‼ digits): what VS16 widens. */
const EMOJI_ANY = /\p{Emoji}/u

/** A whole string's width in cells. ASCII, nearly all of a screen, skips the table. */
export function textWidth(s: string): number {
	if (/^[\x20-\x7e]*$/.test(s)) return s.length
	let w = 0
	let joined = false
	// The width the previous character was counted at, and whether it can be an emoji.
	let last = 0
	let emojiBase = false
	for (const ch of s) {
		const cp = ch.codePointAt(0)!
		// VS16 asks for emoji presentation, and herdr then draws a one-cell base two wide.
		// Measured in a herdr pane: `printf 'A❤️\033[6GY'` read back as A, ❤️, two spaces, Y —
		// ❤️ took columns 2-3 — and `1️` `☺️` `‼️` the same, while `a` + VS16 (not an emoji
		// character) stayed one cell. Counted as one, every span after it sat a cell left.
		if (cp === 0xfe0f && last === 1 && emojiBase) {
			w += 1
			last = 2
			continue
		}
		// After a zero-width joiner the next emoji is drawn into the same glyph (👩‍💻).
		const c = joined ? 0 : cellWidth(cp)
		w += c
		last = c
		emojiBase = c === 1 && EMOJI_ANY.test(ch)
		joined = cp === 0x200d
	}
	return w
}

// --- SGR ----------------------------------------------------------------------------------

type Pen = Omit<GridStyle, 'id'>

/** An extended color (`38;5;n`, `38;2;r;g;b`) starting at params[i]; returns it and how many
 *  params it used, so the caller can skip them. */
function extended(p: number[], i: number): { color?: string; used: number } {
	if (p[i + 1] === 5) return { color: color256(p[i + 2]), used: 3 }
	if (p[i + 1] === 2) return { color: rgb(p[i + 2] ?? 0, p[i + 3] ?? 0, p[i + 4] ?? 0), used: 5 }
	return { used: 1 }
}

/** One SGR sequence's parameters applied to the pen, in order, as a terminal does. */
export function applySgr(pen: Pen, raw: string): Pen {
	// `38:2::r:g:b` (the ITU colon form) is read as its semicolon twin. The empty field
	// after `2:` is a color-space id that nobody sends a value for; dropping empties here
	// would also turn `ESC[;1m` into `1`, so only colon runs are collapsed.
	const norm = raw.replace(/:(?=:)/g, '').replace(/:/g, ';')
	const p = norm === '' ? [0] : norm.split(';').map((x) => (x === '' ? 0 : Number(x)))
	let out: Pen = { ...pen }
	for (let i = 0; i < p.length; i++) {
		const c = p[i]
		if (c === 0) out = {}
		else if (c === 1) out.bold = true
		else if (c === 2) out.faint = true
		else if (c === 3) out.italic = true
		else if (c === 4 || c === 21) out.underline = true
		else if (c === 7) out.inverse = true
		else if (c === 8) out.invisible = true
		else if (c === 9) out.strikethrough = true
		else if (c === 22) {
			delete out.bold
			delete out.faint
		} else if (c === 23) delete out.italic
		else if (c === 24) delete out.underline
		else if (c === 27) delete out.inverse
		else if (c === 28) delete out.invisible
		else if (c === 29) delete out.strikethrough
		else if (c >= 30 && c <= 37) out.foreground = BASE16[c - 30]
		else if (c >= 90 && c <= 97) out.foreground = BASE16[c - 90 + 8]
		else if (c >= 40 && c <= 47) out.background = BASE16[c - 40]
		else if (c >= 100 && c <= 107) out.background = BASE16[c - 100 + 8]
		else if (c === 39) delete out.foreground
		else if (c === 49) delete out.background
		else if (c === 38 || c === 48) {
			const { color, used } = extended(p, i)
			if (color) out[c === 38 ? 'foreground' : 'background'] = color
			i += used - 1
		}
		// anything else (blink, fonts, overline) has no field in the grid and is ignored
	}
	return out
}

/** Escape sequences: CSI (SGR or otherwise), OSC up to BEL or ST, ones with an intermediate
 *  byte such as the charset switch `ESC ( B`, and two-byte ESC x. */
const ESCAPE = /\x1b(?:\[([0-9;:?<=>]*)([@-~])|\][^\x07\x1b]*(?:\x07|\x1b\\)?|[ -/]+[0-~]|[@-Z\\-_]|.)?/gu

/** Kitty's picture cells: the placeholder and the marks that place each one in its image. */
const PICTURE_CELLS = /((?:\u{10EEEE}\p{Mn}*)+)/u

/** The pen as a stable key, so two runs in the same look share one style id. */
const keyOf = (pen: Pen) =>
	JSON.stringify([pen.foreground, pen.background, pen.bold, pen.faint, pen.italic, pen.underline, pen.strikethrough, pen.inverse, pen.invisible])

/**
 * ANSI text to `{render_grid}`. One span per run of identically styled text on a row, at
 * the cell column it starts in. Style id 0 is the plain style and is always present.
 */
export function ansiGrid(text: string, opts: GridOptions = {}): { render_grid: RenderGrid } {
	let lines = text.split(/\r?\n/)
	// A final newline ends the last row; it does not start another.
	if (lines.length > 1 && lines[lines.length - 1] === '') lines.pop()
	if (opts.rows !== undefined && opts.rows > 0 && lines.length > opts.rows) lines = lines.slice(lines.length - opts.rows)

	const styles: GridStyle[] = [{ id: 0 }]
	const ids = new Map<string, number>([[keyOf({}), 0]])
	const styleId = (pen: Pen) => {
		const k = keyOf(pen)
		let id = ids.get(k)
		if (id === undefined) {
			id = styles.length
			ids.set(k, id)
			const st: GridStyle = { id }
			for (const [f, v] of Object.entries(pen)) if (v !== undefined) (st as Record<string, unknown>)[f] = v
			styles.push(st)
		}
		return id
	}

	const spans: GridSpan[] = []
	let widest = 0
	// The pen carries from row to row, as it does on a terminal; herdr resets at every row
	// start anyway, but a host that does not must not lose a color at a line break.
	let pen: Pen = {}
	lines.forEach((line, row) => {
		let col = 0
		let run = ''
		let runCol = 0
		let runId = styleId(pen)
		const flush = () => {
			if (run) spans.push({ row, column: runCol, style_id: runId, text: run })
			run = ''
		}
		const put = (s: string) => {
			// Picture cells never share a span with text: every reader knows a picture by a span
			// that STARTS with one, and an indent in the picture's color hid whole rows (B-48).
			for (const part of s.includes('\u{10EEEE}') ? s.split(PICTURE_CELLS) : [s]) if (part) add(part)
		}
		const add = (s: string) => {
			if (run && s.startsWith('\u{10EEEE}') !== run.startsWith('\u{10EEEE}')) flush()
			const id = styleId(pen)
			if (id !== runId) {
				flush()
				runId = id
			}
			if (!run) runCol = col
			run += s
			col += textWidth(s)
		}
		let last = 0
		ESCAPE.lastIndex = 0
		for (let m = ESCAPE.exec(line); m; m = ESCAPE.exec(line)) {
			if (m.index > last) put(plain(line.slice(last, m.index), col))
			if (m[2] === 'm') pen = applySgr(pen, m[1] ?? '')
			last = ESCAPE.lastIndex
		}
		if (last < line.length) put(plain(line.slice(last), col))
		flush()
		widest = Math.max(widest, col)
	})

	return {
		render_grid: {
			rows: Math.max(opts.rows ?? 0, lines.length, 1),
			columns: Math.max(opts.columns ?? 0, widest, 1),
			styles,
			row_spans: spans,
			terminal_foreground: opts.foreground ?? DEFAULT_FOREGROUND,
			terminal_background: opts.background ?? DEFAULT_BACKGROUND,
		},
	}
}

/** Text between escapes with tabs expanded (to the next multiple of 8, from `col`) and other
 *  control characters dropped, so nothing invisible shifts a column. */
function plain(s: string, col: number): string {
	if (!/[\x00-\x1f\x7f]/.test(s)) return s
	let out = ''
	for (const ch of s) {
		if (ch === '\t') {
			// Measured from the text so far rather than char by char, so a VS16 widening the
			// character before it (see textWidth) still moves the tab stop.
			const n = 8 - ((col + textWidth(out)) % 8)
			out += ' '.repeat(n)
		} else if (!/[\x00-\x1f\x7f]/.test(ch)) out += ch
	}
	return out
}
