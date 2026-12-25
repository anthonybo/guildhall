/**
 * Which picture each of Claude Code's own thumbnails is.
 *
 * Claude Code draws a small framed thumbnail for every image a tool returned, several
 * side by side, and prints no file name: a browser screenshot never had one. So the name
 * above a picture, which is how `shown.ts` finds one, is not there to look up.
 *
 * Each thumbnail does have an id: the kitty protocol puts it in the color of its cells.
 * Measured: the ids only count up (7F168C, 7F168D, 7F168E), and the same file opened twice
 * gets two, so an id says nothing about WHICH picture it is. What does is the order. The
 * screen and the transcript hold the same messages and the same images in the same order,
 * so the images between two messages are the thumbnails between them.
 *
 * A wrong picture is worse than none: whenever the two sides do not count the same and
 * the difference cannot be explained, nothing is answered and the client keeps its label.
 */
import path from 'node:path'
import type { Entry } from './history.ts'

const PLACEHOLDER = '\u{10EEEE}'
const FILE = /[\w@%+=,.-]+\.(?:png|jpe?g|gif|webp|heic|tiff?|bmp)\b/gi
/** Letters and digits a line needs before it can stand for a message: "yeah" is in every
 *  conversation many times over. */
const ENOUGH = 12

type Grid = {
	rows: number
	styles: { id: number; foreground?: string }[]
	row_spans: { row: number; column: number; text: string; style_id: number }[]
}
type Pic = { id: string; top: number; bottom: number; left: number; name: string | null; framed: boolean }
type Item = { pic: Pic } | { says: string; role: Entry['role'] }

/** Only the letters and digits: the terminal wraps a message and drops its markdown. */
const bare = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '')

/** The pictures and the message openings on a screen, top to bottom. */
export function landmarks(g: Grid): Item[] {
	const color = new Map(g.styles.map((s) => [s.id, s.foreground?.replace('#', '').toUpperCase() ?? '']))
	const text: string[] = Array.from({ length: g.rows }, () => '')
	const pics: Pic[] = []
	for (const sp of [...g.row_spans].sort((a, b) => a.row - b.row || a.column - b.column)) {
		const framed = text[sp.row]!.trimEnd().endsWith('│')
		text[sp.row] += sp.text
		const id = sp.text.startsWith(PLACEHOLDER) ? color.get(sp.style_id) : undefined
		if (!id) continue
		const open = pics.find((p) => p.id === id && p.bottom >= sp.row - 1)
		if (open) {
			open.bottom = sp.row
			open.left = Math.min(open.left, sp.column)
		} else pics.push({ id, top: sp.row, bottom: sp.row, left: sp.column, name: null, framed })
	}
	// Named only by a preview that prints its file's name; a thumbnail has its frame there.
	for (const p of pics) if (!p.framed) p.name = text[p.top - 1]?.match(FILE)?.at(-1) ?? null
	const at: { row: number; col: number; item: Item }[] = pics.map((pic) => ({ row: pic.top, col: pic.left, item: { pic } }))
	text.forEach((t, row) => {
		const m = /^\s*([⏺●❯>])\s+(\S.*)$/u.exec(t)
		if (m) at.push({ row, col: -1, item: { says: bare(m[2]!), role: m[1] === '❯' || m[1] === '>' ? 'user' : 'assistant' } })
	})
	return at.sort((a, b) => a.row - b.row || a.col - b.col).map((x) => x.item)
}

/** The transcript reference (`imageAt`) of each thumbnail that can be told for certain.
 *
 *  Claude Code's thumbnails have a frame; the image-preview plugin's pictures have none,
 *  and show only what Read opened. Both can be on screen for the SAME image (measured: four
 *  pictures for two files), so each kind is counted by itself. */
export function matchThumbs(items: Item[], entries: Entry[]): Map<string, string> {
	const only = (framed: boolean) => items.filter((it) => !('pic' in it) || it.pic.framed === framed)
	const reads = new Set(entries.flatMap((e) => (e.kind === 'tool' && e.tool === 'Read' && e.id ? [e.id] : [])))
	const opened = entries.filter((e) => e.kind !== 'image' || (e.for && reads.has(e.for)))
	return new Map([...matchKind(only(true), entries), ...matchKind(only(false), opened)])
}

function matchKind(items: Item[], entries: Entry[]): Map<string, string> {
	const words = entries.map((e) => (e.kind === 'text' || e.kind === 'thinking' ? bare(e.text) : ''))
	// From the bottom up, each message the newest one that is older than the last found.
	const found = new Map<number, number>()
	let below = entries.length
	for (let i = items.length - 1; i >= 0; i--) {
		const it = items[i]!
		if ('pic' in it || it.says.length < ENOUGH) continue
		for (let j = below - 1; j >= 0; j--) {
			if (entries[j]!.role !== it.role || !words[j]!.startsWith(it.says)) continue
			found.set(i, j)
			below = j
			break
		}
	}
	// An image counts where its call was MADE, not where it answered: calls made together
	// answer in any order, and the screen keeps the order they were made in.
	const calls = new Map<string, number>()
	entries.forEach((e, j) => e.kind === 'tool' && e.id && calls.set(e.id, j))
	const images = entries
		.map((e, j) => ({ e, j, at: calls.get(e.for ?? '') ?? j }))
		.filter((x) => x.e.kind === 'image' && x.e.image)
		.sort((a, b) => a.at - b.at || a.j - b.j)

	const out = new Map<string, string>()
	const edges = [-1, ...[...found.keys()].sort((a, b) => a - b), items.length]
	for (let k = 0; k + 1 < edges.length; k++) {
		const from = edges[k]!
		const to = edges[k + 1]!
		const pics = items.slice(from + 1, to).flatMap((it) => ('pic' in it ? [it.pic] : []))
		if (!pics.length) continue
		const above = found.get(from)
		const under = found.get(to)
		if (above === undefined && under === undefined) continue
		const all = images.filter((x) => x.at > (above ?? -1) && x.at < (under ?? entries.length))
		const tools = all.filter((x) => x.e.for)
		let these = [tools, all].find((l) => l.length === pics.length)
		// Open at one end, some of the images are simply off the screen or not drawn yet, so
		// they are counted from the end that is known. Not across a message that could not
		// be placed: the images could belong to either side of it.
		const unsure = items.slice(from + 1, to).some((it) => 'says' in it)
		if (!these && !unsure && tools.length === all.length && all.length > pics.length) {
			if (under === undefined) these = all.slice(0, pics.length)
			else if (above === undefined) these = all.slice(-pics.length)
		}
		if (!these) continue
		// A named preview among them has to agree, or the count matched by accident.
		const wrong = pics.some((p, n) => {
			const call = entries[these[n]!.at]
			return p.name && call?.tool === 'Read' && path.basename(call.text) !== p.name
		})
		if (!wrong) pics.forEach((p, n) => out.set(p.id, these[n]!.e.image!))
	}
	return out
}
