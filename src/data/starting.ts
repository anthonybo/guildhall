/**
 * Claude processes that are running but have not registered yet — and so, until now,
 * did not exist as far as guildhall could tell.
 *
 * Claude Code writes `<pid>.json` to the registry only once the folder is trusted. A
 * session opened in a folder it has not seen sits on "Is this a project you created or
 * one you trust?" with no registry entry, and `claude agents --json` omits it too. That
 * is exactly how a resumed session went missing: cmux relaunched it after a restart, it
 * stopped on that prompt, and for two days nothing showed it was there — and the only
 * way to answer was to be at the Mac, which is the one place someone using guildhall is
 * not.
 *
 * What Claude Code DOES write from the start is `<pid>.<hash>.key` beside the registry.
 * Measured: the stuck session had its key from 22 seconds after launch and no `.json`
 * until the prompt was answered two days later. So a live pid with a key and no json is
 * a session waiting on something before it can start.
 *
 * Key files outlive their processes and pids get reused — of three stale keys here, two
 * pids belonged to postgres and a shell. So a candidate counts only if its process is
 * `claude` and started within a few minutes of its key being written.
 */
import fs from 'node:fs'
import path from 'node:path'
import { type Deps, cwdOf, describe, idleTtys as foregroundIdle } from '../platform/processes.ts'
import { SESS_DIR } from './paths.ts'

/** `tty` is `''` on Windows, which has none. */
export type Starting = { pid: number; tty: string; id: string; cwd: string }

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

/**
 * Long enough that a normal start, which registers right after its key, never flashes up
 * as a row; short enough that a stuck one shows long before anyone gives up on it.
 */
const GRACE = 10_000

/** Per key file, because a process's start, terminal and arguments never change. `null`
 *  is a key whose pid is now something else, remembered so it is not asked about again. */
const seen = new Map<string, Starting | null>()

/**
 * Who a pid is, once: `claude` started near its key, or null. `undefined` is "not known
 * yet" — Windows, while its process snapshot is still being taken — and is NOT remembered,
 * so the next poll asks again instead of writing the session off for good.
 *
 * On Windows there is no tty (so `''`) and no readable cwd (so `''`, which the room shows
 * as a plain `claude`); the terminal layer places these rows by pid there.
 */
function identify(pid: number, keyAt: number, deps?: Deps): Starting | null | undefined {
	const info = describe(pid, keyAt, deps)
	if (info === undefined) return undefined
	if (!info) return null
	const { tty, started, program, args: rest } = info
	if (program !== 'claude' || tty === '??') return null
	if (!started || Math.abs(keyAt - started) > 5 * 60_000) return null
	// The conversation it is opening, when the command line names one. `spawn` always
	// names one, so a session guildhall started keeps the same id from its first second
	// to its registered life and the terminal opened on it never loses its target.
	const named = /\s(?:--resume|--session-id|-r)[ =]([0-9a-f-]{36})\b/i.exec(` ${rest}`)?.[1]
	const cwd = cwdOf(pid, deps) ?? ''
	return { pid, tty: tty ?? '', id: named && UUID.test(named) ? named : `starting-${pid}`, cwd }
}

/**
 * Live, unregistered Claude processes. `dir` is a parameter for the tests, as in registry.ts.
 *
 * Cheap on the poll: one directory listing and a `kill(pid, 0)` per key without a json.
 * `ps` and `lsof` run once per key file, ever.
 */
export function startingSessions(dir = SESS_DIR, now = Date.now(), deps?: Deps): Starting[] {
	let files: string[]
	try {
		files = fs.readdirSync(dir)
	} catch {
		return []
	}
	const have = new Set(files)
	const out: Starting[] = []
	const keys = new Set<string>()
	for (const f of files) {
		const pid = Number(/^(\d+)\.[0-9a-f]+\.key$/.exec(f)?.[1])
		if (!pid || have.has(`${pid}.json`)) continue
		keys.add(f)
		try {
			process.kill(pid, 0)
		} catch {
			// Forgotten the moment it dies, not when its key goes: keys outlive their
			// processes, and a remembered answer for a pid the OS hands out again would
			// bring the row back on someone else's terminal without `ps` being asked.
			seen.delete(f)
			continue
		}
		let s = seen.get(f)
		if (s === undefined) {
			let at: number
			try {
				at = fs.statSync(path.join(dir, f)).mtimeMs
			} catch {
				continue
			}
			if (now - at < GRACE) continue
			const who = identify(pid, at, deps)
			if (who === undefined) continue
			s = who
			seen.set(f, s)
		}
		if (s) out.push(s)
	}
	// Only keys still present and unregistered are remembered — see registry.ts's `prune`
	// rule: nothing here may grow for the life of a program left running for days.
	for (const k of seen.keys()) if (!keys.has(k)) seen.delete(k)
	return out
}

/**
 * Whether a terminal is a bare shell at its prompt — nothing running in the foreground
 * but the shell itself.
 *
 * The one condition under which typing a command into a tab is safe: a session's tab
 * left behind when it closed holds exactly that. Anything else in the foreground — an
 * editor, a build, a `claude` that is already back — and the keystrokes would land in it.
 * Measured on this machine: an emptied tab's foreground is `-/bin/zsh` alone (`S+`); a
 * live one's is claude and its helpers.
 */
export function idleShell(tty: string): boolean {
	return /^ttys?\d+$/.test(tty) && idleTtys().has(tty)
}

/**
 * Every terminal whose foreground is a bare shell, from ONE `ps`.
 *
 * For callers checking many tabs at once — the closed list asks about every tab a
 * session left behind, and a `ps` each would stall the server once per tab.
 */
export function idleTtys(): Set<string> {
	return foregroundIdle()
}
