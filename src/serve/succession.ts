/**
 * The newest guildhall answers. Every process that can answer locally (the room, the
 * headless service, the guard) lists itself here with when it started, and a holder that
 * sees a newer one lets go so it can take over.
 *
 * Why: whoever held the socket or pipe used to keep it until it exited. After an update
 * the restarted service is the new code, but a room left open from days before still held
 * the pipe, so the PC's notifications kept coming from the old code: links without the
 * computer's name, sessions named after the home folder (B-27, 2026-12-15). The Mac only
 * looked right because its login service restarts in under a second and claims the socket
 * before the old room's 30 s retry comes round, a race rather than a rule.
 *
 * Each entry is refreshed on every retry tick. One not refreshed for STALE_MS is a process
 * that died without cleaning up, or a pid the system has since reused for something else,
 * and is ignored and removed: otherwise a reused pid could look like a newer guildhall
 * forever, and nobody would answer at all.
 */
import fs from 'node:fs'
import path from 'node:path'
import { configPath } from '../config.ts'

/** When this process started, which is what "newer" means. */
export const STARTED = Math.round(Date.now() - process.uptime() * 1000)

type Entry = { pid: number; at: number; beat: number }

const dirOf = () => path.join(path.dirname(configPath()), 'answerers')

function alive(pid: number): boolean {
	try {
		process.kill(pid, 0)
		return true
	} catch (e) {
		return (e as NodeJS.ErrnoException).code === 'EPERM'
	}
}

/** Say this process is here, now. Called on every tick, so the entry stays fresh. */
export function enlist(now = Date.now(), dir = dirOf(), me: { pid: number; at: number } = { pid: process.pid, at: STARTED }) {
	try {
		fs.mkdirSync(dir, { recursive: true, mode: 0o700 })
		fs.writeFileSync(path.join(dir, `${me.pid}.json`), JSON.stringify({ pid: me.pid, at: me.at, beat: now } satisfies Entry), { mode: 0o600 })
	} catch {
		// Not listed means not preferred, never fewer answerers: the claim still works.
	}
}

/** Remove this process's entry, on the way out. */
export function leave(dir = dirOf(), pid = process.pid) {
	try {
		fs.rmSync(path.join(dir, `${pid}.json`), { force: true })
	} catch {}
}

/**
 * Whether another live guildhall started after this one. Ties go to the higher pid, so two
 * started in the same millisecond still agree on one.
 */
export function newerRunning(staleMs: number, now = Date.now(), dir = dirOf(), me: { pid: number; at: number } = { pid: process.pid, at: STARTED }): boolean {
	let names: string[]
	try {
		names = fs.readdirSync(dir).filter((n) => /^\d+\.json$/.test(n))
	} catch {
		return false
	}
	let newer = false
	for (const n of names) {
		const file = path.join(dir, n)
		let e: Entry
		try {
			e = JSON.parse(fs.readFileSync(file, 'utf8'))
		} catch {
			continue
		}
		if (e.pid === me.pid) continue
		if (typeof e.at !== 'number' || typeof e.beat !== 'number' || now - e.beat > staleMs || !alive(e.pid)) {
			try {
				fs.rmSync(file, { force: true })
			} catch {}
			continue
		}
		if (e.at > me.at || (e.at === me.at && e.pid > me.pid)) newer = true
	}
	return newer
}
