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
import { execFileSync } from 'node:child_process'
import { SESS_DIR } from './paths.ts'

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

const sh = (cmd: string, args: string[]) => {
	try {
		return execFileSync(cmd, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] })
	} catch {
		return ''
	}
}

/** Who a pid is, once: `claude` started near its key, or null. */
function identify(pid: number, keyAt: number): Starting | null {
	const ps = sh('ps', ['-o', 'tty=,lstart=,args=', '-p', String(pid)]).trim()
	// `ttysNNN  Fri Oct 30 16:30:10 2026     /path/to/claude --resume <id> …`
	const m = /^(\S+)\s+(\w{3} \w{3}\s+\d+ [\d:]+ \d{4})\s+(\S+)(.*)$/.exec(ps)
	if (!m) return null
	const [, tty, lstart, bin, rest] = m
	if (path.basename(bin) !== 'claude' || tty === '??') return null
	const started = Date.parse(lstart)
	if (!started || Math.abs(keyAt - started) > 5 * 60_000) return null
	// The conversation it is opening, when the command line names one. `spawn` always
	// names one, so a session guildhall started keeps the same id from its first second
	// to its registered life and the terminal opened on it never loses its target.
	const named = /\s(?:--resume|--session-id|-r)[ =]([0-9a-f-]{36})\b/i.exec(rest)?.[1]
	const cwd = /^n(.+)$/m.exec(sh('lsof', ['-a', '-p', String(pid), '-d', 'cwd', '-Fn']))?.[1] ?? ''
	return { pid, tty, id: named && UUID.test(named) ? named : `starting-${pid}`, cwd }
}

/**
 * Live, unregistered Claude processes. `dir` is a parameter for the tests, as in registry.ts.
 *
 * Cheap on the poll: one directory listing and a `kill(pid, 0)` per key without a json.
 * `ps` and `lsof` run once per key file, ever.
 */
export function startingSessions(dir = SESS_DIR, now = Date.now()): Starting[] {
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
			s = identify(pid, at)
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
	const fg = new Map<string, string[]>()
	for (const line of sh('ps', ['-axo', 'tty=,stat=,comm=']).split('\n')) {
		const [tty, stat, ...comm] = line.trim().split(/\s+/)
		if (!tty || tty === '??' || !stat?.includes('+')) continue
		fg.set(tty, [...(fg.get(tty) ?? []), comm.join(' ')])
	}
	const idle = new Set<string>()
	for (const [tty, comms] of fg) if (comms.every((c) => /^(zsh|bash|fish|sh)$/.test(path.basename(c.replace(/^-/, ''))))) idle.add(tty)
	return idle
}
