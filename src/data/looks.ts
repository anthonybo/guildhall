/**
 * Which character each session wears, kept for the session's whole life.
 *
 * Looks used to be handed out by position in the sorted list of live sessions
 * (`assignLooks`), so a session starting or ending AHEAD of another in that order
 * moved everyone after it onto a different character. Sorting is by cwd, and
 * anything under /private/tmp sorts before /Users: each throwaway session opened
 * for a test reshuffled the whole office, on the phone and in the browser alike.
 *
 * Now a session keeps the look it was first given. A new one takes the first look in
 * the same sequence (`lookAt`: the six sheets, then hue steps) that no LIVE session is
 * wearing, so looks stay distinct exactly as before until the sheets run out. The
 * record survives a restart in `looks.json` beside the config — not a secret, so a
 * plain file — or every deploy would deal the characters out again.
 */
import fs from 'node:fs'
import path from 'node:path'
import { configPath } from '../config.ts'
import { paletteCount } from '../characters.ts'

type Look = { palette: number; hueShift: number }

/** Session id → its slot in the look sequence. */
const kept = new Map<string, number>()
let loaded = false
let saved = ''
/** The file's mtime as last read or written here. Several processes deal looks — the
 *  headless service (browser, phone, menu bar) and a terminal room each run their own
 *  poll — so a change made by another one is read before dealing, or the room and the
 *  browser would hand the same new session two different characters. */
let seenAt = 0

/** Slots a reroll draws from: the six sheets at six hues (0-275°), 36 looks. The first
 *  dealing still walks them in order; a reroll picks among the ones nobody live wears. */
export const SLOTS = 36

/** Gone sessions are remembered this long, so one that drops out of a poll for a moment
 *  — a registry file mid-write — comes back as itself rather than as a stranger. */
const REMEMBER = 200

const file = () => path.join(path.dirname(configPath()), 'looks.json')

/** The look in slot `i`: every sheet first, then the sheets again 55° round the hue
 *  wheel — the order `assignLooks` has always used, so the first sessions look as before. */
export function lookAt(i: number): Look {
	const n = paletteCount()
	return { palette: i % n, hueShift: Math.floor(i / n) * 55 }
}

/** Reads the file when it is new to this process or another process has changed it
 *  since. One stat per poll; the read only on a change. The file wins: whatever another
 *  process dealt or rerolled is what this one shows too. */
function load() {
	let mtime = 0
	try {
		mtime = fs.statSync(file()).mtimeMs
	} catch {
		// none yet
	}
	if (loaded && mtime === seenAt) return
	loaded = true
	seenAt = mtime
	if (!mtime) return
	try {
		const raw = JSON.parse(fs.readFileSync(file(), 'utf8')) as Record<string, unknown>
		kept.clear()
		for (const [id, slot] of Object.entries(raw)) if (Number.isInteger(slot) && (slot as number) >= 0) kept.set(id, slot as number)
		saved = JSON.stringify(Object.fromEntries(kept))
	} catch {
		// unreadable: keep what this process knows, which is what there was before
	}
}

function save() {
	const now = JSON.stringify(Object.fromEntries(kept))
	if (now === saved) return
	saved = now
	try {
		fs.mkdirSync(path.dirname(file()), { recursive: true })
		// Written to a temporary name and renamed into place, so another process reading
		// mid-write sees the old record or the new one, never half of one.
		const tmp = `${file()}.${process.pid}`
		fs.writeFileSync(tmp, now)
		fs.renameSync(tmp, file())
		seenAt = fs.statSync(file()).mtimeMs
	} catch {
		// a look that is not remembered across a restart is a cosmetic loss, not a failure
	}
}

/**
 * A new look for one session, chosen by the person ("a way to generate a new one if I
 * don't like the one I have"): a random slot that no live session wears, other than
 * its own. Kept like any other look from then on. Null when the id is not live.
 */
export function rerollLook(id: string, liveIds: string[], random = Math.random): Look | null {
	load()
	if (!liveIds.includes(id)) return null
	const mine = kept.get(id)
	const taken = new Set(liveIds.filter((x) => x !== id).map((x) => kept.get(x)))
	const free = Array.from({ length: SLOTS }, (_, i) => i).filter((i) => i !== mine && !taken.has(i))
	if (!free.length) return mine === undefined ? null : lookAt(mine)
	const slot = free[Math.floor(random() * free.length)]!
	kept.delete(id) // re-inserted last, so a reroll also counts as recent for the forgetting
	kept.set(id, slot)
	save()
	return lookAt(slot)
}

/**
 * Looks for the live sessions, `ids` in the order new ones should be dealt (cwd order,
 * so a repo's sessions read as one team the first time round). Sessions already known
 * keep theirs whatever else starts or ends.
 */
export function stableLooks(ids: string[]): Map<string, Look> {
	load()
	const used = new Set<number>()
	for (const id of ids) {
		const slot = kept.get(id)
		if (slot === undefined) continue
		// Two live sessions on one slot (a file edited by hand, or from before the sheet
		// count changed): the first keeps it, the other is dealt a new one below.
		if (used.has(slot)) kept.delete(id)
		else used.add(slot)
	}
	let next = 0
	for (const id of ids) {
		if (kept.has(id)) continue
		while (used.has(next)) next++
		kept.set(id, next)
		used.add(next)
	}
	// Forget the oldest gone sessions past the limit; Map keeps insertion order.
	const live = new Set(ids)
	let extra = kept.size - live.size - REMEMBER
	for (const id of kept.keys()) {
		if (extra <= 0) break
		if (!live.has(id)) {
			kept.delete(id)
			extra--
		}
	}
	save()
	return new Map(ids.map((id) => [id, lookAt(kept.get(id)!)]))
}

/** For the tests: forget everything, and read the file again next time. */
export function resetLooks() {
	kept.clear()
	loaded = false
	saved = ''
	seenAt = 0
}
