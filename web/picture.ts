/**
 * Where a terminal is drawing a picture, found from its text grid. Pure: no DOM.
 *
 * The kitty graphics protocol's placeholder mode puts U+10EEEE in every cell an image
 * covers, with combining marks giving that cell's place in the image. cmux reports
 * those cells as text and nothing else. Painted as text they came out as a tall blank
 * hole on a phone, with everything after the picture apparently gone. Measured on a
 * real session: 578 placeholder cells over 12 rows, for one screenshot preview.
 */

export const PLACEHOLDER = '\u{10EEEE}'

export type Picture = {
	/** First and last row the picture covers. */
	top: number
	bottom: number
	/** First and last column it covers. */
	left: number
	right: number
	/** The file name printed just above it, when there is one. */
	name: string | null
	/** The style of its cells. The protocol puts the image's id in their text color, so
	 *  this is what still identifies the picture once its name has scrolled off the top. */
	style: number
}

type Span = { row: number; column: number; text: string; style_id: number }

/** Image files by name, as Claude Code prints one under a Read: `w-all.png`. */
const FILE = /[\w@%+=,.-]+\.(?:png|jpe?g|gif|webp|heic|tiff?|bmp)\b/gi

/** Every picture on the screen, top to bottom and left to right. Cells of one color are
 *  one picture: Claude Code sets its thumbnails side by side, and taking a row of
 *  placeholders as one picture drew three screenshots as one label. */
export function pictures(spans: Span[], rows: number): Picture[] {
	const text = new Map<number, string>()
	const out: Picture[] = []
	for (const sp of [...spans].sort((a, b) => a.row - b.row || a.column - b.column)) {
		text.set(sp.row, (text.get(sp.row) ?? '') + sp.text)
		if (!sp.text.startsWith(PLACEHOLDER) || sp.row >= rows) continue
		const width = [...sp.text].filter((ch) => ch === PLACEHOLDER).length
		const right = sp.column + Math.max(1, width) - 1
		const open = out.find((p) => p.style === sp.style_id && p.bottom >= sp.row - 1)
		if (open) {
			open.bottom = sp.row
			open.left = Math.min(open.left, sp.column)
			open.right = Math.max(open.right, right)
		} else out.push({ top: sp.row, bottom: sp.row, left: sp.column, right, name: null, style: sp.style_id })
	}
	// The name is on the line above, or the one above that when a blank row sits between.
	// The last file name on the line, if a line names several. Not over a thumbnail's
	// frame: what is above that is a sentence, which may mention some other file.
	for (const p of out) {
		if (FRAME.test(text.get(p.top - 1) ?? '')) continue
		for (const above of [p.top - 1, p.top - 2]) {
			const hits = (text.get(above) ?? '').match(FILE)
			if (!hits) continue
			p.name = hits.at(-1)!
			break
		}
	}
	return out
}

/** The top or bottom of the frames around a row of thumbnails, and nothing else. */
export const FRAME = /^\s*(?:[╭╰]─+[╮╯]\s*)+$/
