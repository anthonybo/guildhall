/**
 * The Windows tray's view of the room: the snapshot the Mac's menu bar reads from the
 * local socket, written to a file instead.
 *
 * On Windows the local answer is a named pipe that says nothing, because Node cannot give
 * a pipe a private security descriptor (see local.ts). A file in the config folder can be
 * private: it sits in the user's profile, whose permissions admit only that user, the
 * same reach as the Mac's 0600 socket. So the guildhall that answers locally (the one
 * elected in succession.ts) also keeps `bar.json` current, and the tray watches it.
 *
 * Written when what it says changes, and at least every HEARTBEAT so the tray can tell a
 * guildhall that is running from one that stopped. "What it says" leaves out the parts
 * that move every tick on their own (`at`, each session's `stale`): comparing those made
 * a "push only on change" guard here once push 8KB every two seconds forever (MISTAKES.md).
 */
import fs from 'node:fs'
import path from 'node:path'
import { configPath } from '../config.ts'

/** The tray treats a file older than three of these as "guildhall is not running". */
export const HEARTBEAT = 10_000

export const barPath = () => path.join(path.dirname(configPath()), 'bar.json')

/** The payload with its self-moving parts removed, for "did anything change". */
export const meaning = (payload: string) => payload.replace(/"at":\d+,?/g, '').replace(/"stale":\d+,?/g, '')

let last = ''
let wrote = 0

/**
 * Write the payload if it says something new or the heartbeat is due. Atomic: written
 * beside the file and renamed over it, so the tray never reads half a snapshot.
 * Returns whether it wrote.
 */
export function writeBar(payload: string, now = Date.now(), file = barPath()): boolean {
	const said = meaning(payload)
	if (said === last && now - wrote < HEARTBEAT) return false
	const tmp = `${file}.${process.pid}.tmp`
	try {
		fs.mkdirSync(path.dirname(file), { recursive: true })
		fs.writeFileSync(tmp, payload, { mode: 0o600 })
		fs.renameSync(tmp, file)
	} catch {
		try {
			fs.rmSync(tmp, { force: true })
		} catch {}
		return false
	}
	last = said
	wrote = now
	return true
}

/** Tests only. */
export const resetBar = () => {
	last = ''
	wrote = 0
}
