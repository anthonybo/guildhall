/**
 * The picture a session's terminal is showing, as a file this server may hand out.
 *
 * Claude Code can draw images in the terminal (the kitty graphics protocol, which
 * Ghostty and so cmux speak), and a plugin uses that to preview every image the Read
 * tool opens. cmux's grid carries only the cells the picture covers — U+10EEEE
 * placeholders — never its pixels, and no cmux method returns them. So the browser
 * showed a blank hole where the terminal on the Mac showed the picture.
 *
 * The terminal does print the file's NAME on the line above the picture, and the
 * session's transcript has the full path the Read was given. This joins the two.
 *
 * It is a file server, so it is narrow on purpose: only an image type, only a file this
 * session itself read (as recorded in its own transcript), only a regular file, and only
 * up to a size a phone should be sent. A name is a bare file name; anything with a slash
 * in it is refused before the transcript is even opened.
 */
import fs from 'node:fs'
import path from 'node:path'
import { type Entry, historyPage } from './history.ts'
import { landmarks, matchThumbs } from './thumbs.ts'

export const IMAGE_TYPES: Record<string, string> = {
	'.png': 'image/png',
	'.jpg': 'image/jpeg',
	'.jpeg': 'image/jpeg',
	'.gif': 'image/gif',
	'.webp': 'image/webp',
	'.heic': 'image/heic',
	'.tif': 'image/tiff',
	'.tiff': 'image/tiff',
	'.bmp': 'image/bmp',
}

/** A picture on screen was read recently; this many pages back is far more than a
 *  screen's worth of conversation, and stops a miss from reading a 500MB transcript. */
const MAX_PAGES = 40
/** Bigger than any screenshot here, smaller than anything a phone should download for
 *  a preview. */
export const MAX_IMAGE = 20 * 1024 * 1024

const found = new Map<string, string>()
const missed = new Map<string, number>()
const MISS_MS = 60_000

export function shownImage(sessionId: string, name: string): { file: string; type: string } | null {
	if (!name || name !== path.basename(name) || name.startsWith('.')) return null
	const type = IMAGE_TYPES[path.extname(name).toLowerCase()]
	if (!type) return null
	const key = `${sessionId}\0${name}`
	const usable = (file: string) => {
		try {
			const st = fs.statSync(file)
			return st.isFile() && st.size <= MAX_IMAGE
		} catch {
			return false
		}
	}
	const known = found.get(key)
	if (known && usable(known)) return { file: known, type }
	// A miss reads up to MAX_PAGES of transcript — measured 0.77s on a 538MB one — so it
	// is remembered briefly rather than paid again by every phone that asks. The newest page
	// is still read each time: a screen is drawn a moment before the record names its file,
	// so the first ask often comes too early (B-49).
	const pages = Date.now() - (missed.get(key) ?? 0) < MISS_MS ? 1 : MAX_PAGES
	if (pages > 1) missed.set(key, Date.now())
	let before: number | undefined
	for (let i = 0; i < pages; i++) {
		const page = historyPage(sessionId, before)
		if (!page) return null
		// Newest first: the same name read twice means the later file is the one on screen.
		for (let j = page.entries.length - 1; j >= 0; j--) {
			const e = page.entries[j]!
			if (e.kind !== 'tool' || e.tool !== 'Read' || !path.isAbsolute(e.text) || path.basename(e.text) !== name) continue
			if (!usable(e.text)) continue
			found.set(key, e.text)
			missed.delete(key)
			return { file: e.text, type }
		}
		if (page.cursor === null) return null
		before = page.cursor
	}
	return null
}

/**
 * A picture sent with a message, by the number Claude Code shows in its place:
 * `[Image #N]`. On a terminal without kitty graphics (herdr, Windows) that tag is all the
 * screen ever shows, while the record keeps the picture itself beside the message's text.
 *
 * The newest message whose text carries `[Image #N]` holds it; its K-th tag is its K-th
 * pasted picture, in the order history numbers them. Returns the history reference for
 * `imageAt`, so it is served by the same guarded reader the History screen uses.
 */
export function pastedImage(sessionId: string, n: number): string | null {
	if (!Number.isInteger(n) || n < 1 || n > 999_999) return null
	const tag = `[Image #${n}]`
	let before: number | undefined
	for (let i = 0; i < MAX_PAGES; i++) {
		const page = historyPage(sessionId, before)
		if (!page) return null
		for (let j = page.entries.length - 1; j >= 0; j--) {
			const e = page.entries[j]!
			if (e.role !== 'user' || e.kind !== 'text' || e.line === undefined || !e.text.includes(tag)) continue
			const k = [...e.text.matchAll(/\[Image #\d+\]/g)].map((m) => m[0]).indexOf(tag)
			const ref = `${e.line}:${k}`
			if (page.entries.some((x) => x.kind === 'image' && x.image === ref && !x.for)) return ref
		}
		if (page.cursor === null) return null
		before = page.cursor
	}
	return null
}

/** Pages read to place a screen's thumbnails: the messages on it are recent. */
const THUMB_PAGES = 8
/** What each thumbnail turned out to be, by session: once told it stays told, however far
 *  the messages that placed it scroll off. An id is never used twice in one run. */
const thumbs = new Map<string, Map<string, string>>()
const KEEP_THUMBS = 400

/** One of Claude Code's own thumbnails, by its id, as a reference for `imageAt`; null when
 *  it cannot be told which picture it is. See thumbs.ts. */
export async function thumbImage(sessionId: string, thumb: string, grid: () => Promise<string | null>): Promise<string | null> {
	const known = thumbs.get(sessionId) ?? new Map<string, string>()
	if (known.has(thumb)) return known.get(thumb)!
	const text = await grid()
	let items: ReturnType<typeof landmarks>
	try {
		items = landmarks(JSON.parse(text ?? '').render_grid)
	} catch {
		return null
	}
	if (!items.some((it) => 'pic' in it && it.pic.id === thumb)) return null
	let entries: Entry[] = []
	let before: number | undefined
	for (let i = 0; i < THUMB_PAGES; i++) {
		const page = historyPage(sessionId, before)
		if (!page) break
		entries = [...page.entries, ...entries]
		const got = matchThumbs(items, entries)
		if (got.has(thumb)) {
			for (const [id, ref] of got) if (!known.has(id)) known.set(id, ref)
			while (known.size > KEEP_THUMBS) known.delete(known.keys().next().value!)
			thumbs.set(sessionId, known)
			return known.get(thumb)!
		}
		if (page.cursor === null) break
		before = page.cursor
	}
	return null
}
