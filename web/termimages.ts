/**
 * The pictures a terminal is drawing, fetched once each and kept as object URLs.
 *
 * Fetched rather than put in an `<img src>`, because the route is behind the control
 * password and that travels in a header an image tag cannot send. Kept, because the
 * screen is repainted from scratch whenever it changes and a picture refetched on every
 * repaint would be a download every two seconds.
 */
import { repaintSoon, term, token } from './termstate.ts'

/** An object URL for each picture that arrived. */
const got = new Map<string, string>()
const asking = new Set<string>()
/** Pictures given up on, and when a repaint may ask again. */
const later = new Map<string, number>()
/**
 * How long to wait before each try, in ms. The screen is drawn a moment BEFORE the session's
 * record says which file it shows, so the first answer is often "no such picture". That
 * answer used to be kept for good, and the picture stayed a line of text (B-49).
 */
const WAITS = [0, 2000, 4000, 9000, 20_000, 40_000]
const GAVE_UP_MS = 60_000
/** Plenty for the pictures one screen shows; past it the oldest are let go. */
const KEEP = 24

/** The picture's URL if it has arrived, or null for now — it is asked for once and the
 *  screen repaints when it lands. `name` is the file name printed above it, or `#RRGGBB`,
 *  the id of a thumbnail Claude Code drew without one. */
export function picture(name: string): string | null {
	const id = term.openId
	if (!id) return null
	const key = `${id}\0${name}`
	const have = got.get(key)
	if (have) return have
	if (!asking.has(key) && Date.now() >= (later.get(key) ?? 0)) {
		asking.add(key)
		void load(id, name, key)
	}
	return null
}

async function load(id: string, name: string, key: string) {
	try {
		for (const wait of WAITS) {
			if (wait) await new Promise((r) => setTimeout(r, wait))
			// The session was closed or changed: nobody is looking. Opened again, it asks anew.
			if (term.openId !== id) return
			const { status, url } = await ask(id, name)
			if (url) {
				if (got.size >= KEEP) {
					const [oldest, url0] = got.entries().next().value!
					URL.revokeObjectURL(url0)
					got.delete(oldest)
				}
				got.set(key, url)
				if (term.openId === id) repaintSoon()
				return
			}
			// A refused password is counted toward the lockout, so it is not tried again here.
			if (status === 401 || status === 403 || status === 429) break
		}
		if (later.size > 200) later.clear()
		later.set(key, Date.now() + GAVE_UP_MS)
	} finally {
		asking.delete(key)
	}
}

/** One try. Status 0 is a computer that could not be reached. */
async function ask(id: string, name: string): Promise<{ status: number; url: string | null }> {
	try {
		const res = await fetch(`/api/image?id=${encodeURIComponent(id)}&${name.startsWith('#') ? `thumb=${name.slice(1)}` : `name=${encodeURIComponent(name)}`}`, {
			headers: { 'x-guildhall-control': token() },
			signal: AbortSignal.timeout(20_000),
		})
		return { status: res.status, url: res.ok ? URL.createObjectURL(await res.blob()) : null }
	} catch {
		return { status: 0, url: null }
	}
}
