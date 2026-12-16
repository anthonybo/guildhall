/**
 * Questions about other processes, answered per operating system.
 *
 * The darwin answers are the commands guildhall always ran, moved here unchanged — same
 * binaries, same flags, same parsing — so a Mac behaves exactly as before. Linux shares
 * them: procps `ps` takes the same `-o` columns and `lsof` is the same tool, found on PATH
 * rather than at macOS's `/usr/sbin`. Windows answers from the snapshot in winprocs.ts,
 * `netstat` and `tasklist`, and says `undefined` where it cannot know rather than guessing.
 *
 * **Windows has no ttys.** Everything keyed by a terminal name answers "none" there.
 * Sessions on Windows are placed by the terminal layer through process ids instead, so a
 * missing tty is the normal state, not a failure.
 */
import path from 'node:path'
import { type Run, run as realRun, runAsync } from './run.ts'
import { type Table, WinProcs, parseNetstat, parseTasklist, programOf } from './winprocs.ts'

export type Deps = { os?: NodeJS.Platform; run?: Run; win?: WinProcs }

/** One snapshot cache per program: the whole point of it is to be shared by every caller. */
const sharedWin = new WinProcs({ run: realRun, runAsync, now: Date.now })

const pick = (d: Deps = {}) => ({ os: d.os ?? process.platform, run: d.run ?? realRun, win: d.win ?? sharedWin })
const lsof = (os: NodeJS.Platform) => (os === 'darwin' ? '/usr/sbin/lsof' : 'lsof')

const quiet = (r: Run, cmd: string, args: string[]) => {
	try {
		return r(cmd, args)
	} catch {
		return ''
	}
}

/**
 * When each pid started, as epoch ms. A pid missing from the map is not running.
 *
 * `undefined` means this platform cannot say, and the caller must keep whatever it was
 * about to judge. Windows answers `undefined` on purpose: registry.ts compares this against
 * the registry's `procStart`, and the format Claude Code writes there on Windows has not
 * been seen — on a Mac it is `ps`'s lstart text in UTC. Comparing against a format
 * nobody has verified could drop a live session silently, which MISTAKES.md records
 * happening once already through exactly this guard; skipping the check costs only the
 * rare recycled pid.
 */
export function startTimes(pids: number[], deps?: Deps): Map<number, number> | undefined {
	const { os, run } = pick(deps)
	if (os === 'win32') return undefined
	const found = new Map<number, number>()
	if (!pids.length) return found
	let out: string
	try {
		out = run('ps', ['-o', 'pid=,lstart=', '-p', pids.join(',')])
	} catch {
		// ps exits 1 when NONE of the pids exist, which is an answer: all gone.
		return found
	}
	for (const line of out.split('\n')) {
		const t = line.trim()
		if (!t) continue
		const sp = t.indexOf(' ')
		// ps prints local time, which is what Date.parse assumes for this format
		found.set(Number(t.slice(0, sp)), Date.parse(t.slice(sp + 1).trim()))
	}
	return found
}

/** `tty` is as `ps` prints it, `??` for none; absent on Windows, which has no ttys. */
export type ProcInfo = { tty?: string; started: number; program: string; args: string }

/**
 * Who one pid is. `null` is "not running, or unreadable"; `undefined` is "not known yet" —
 * only Windows says that, while its snapshot is being taken. `since` is the earliest
 * moment the answer may describe: a table older than the process cannot speak for it.
 */
export function describe(pid: number, since: number, deps?: Deps): ProcInfo | null | undefined {
	const { os, run, win } = pick(deps)
	if (os === 'win32') {
		const table = win.latest(since)
		if (!table) return undefined
		const p = table.get(pid)
		if (!p) return null
		return { started: p.started, ...programOf(p.command || p.name) }
	}
	const ps = quiet(run, 'ps', ['-o', 'tty=,lstart=,args=', '-p', String(pid)]).trim()
	// `ttysNNN  Fri Oct 30 16:30:10 2026     /path/to/claude --resume <id> …`
	const m = /^(\S+)\s+(\w{3} \w{3}\s+\d+ [\d:]+ \d{4})\s+(\S+)(.*)$/.exec(ps)
	if (!m) return null
	const [, tty, lstart, bin, rest] = m
	return { tty, started: Date.parse(lstart), program: path.basename(bin), args: rest }
}

/** The terminal a process is attached to, or '' for one with none. Windows has no ttys,
 *  and its `ps` is Git Bash's, which refuses `-o` and printed "unknown option" into the
 *  server's log on every poll (seen on the PC, 2026-12-15). */
export function ttyOf(pid: number, deps?: Deps): string {
	const { os, run } = pick(deps)
	if (os === 'win32') return ''
	return quiet(run, 'ps', ['-o', 'tty=', '-p', String(pid)]).trim()
}

/** A process's working directory, where the OS will say. Windows keeps it in the
 *  process's own memory, readable only by a debugger-grade API, so it says nothing. */
export function cwdOf(pid: number, deps?: Deps): string | undefined {
	const { os, run } = pick(deps)
	if (os === 'win32') return undefined
	return /^n(.+)$/m.exec(quiet(run, lsof(os), ['-a', '-p', String(pid), '-d', 'cwd', '-Fn']))?.[1]
}

/**
 * Every process's full command line, for finding teammates by their arguments.
 * `undefined` on Windows until its snapshot lands; a caller must not record that as
 * "no teammates".
 */
export function commandLines(since: number, deps?: Deps): Map<number, string> | undefined {
	const { os, run, win } = pick(deps)
	const out = new Map<number, string>()
	if (os === 'win32') {
		const table = win.latest(since)
		if (!table) return undefined
		for (const p of table.values()) if (p.command) out.set(p.pid, p.command)
		return out
	}
	let text: string
	try {
		text = run('ps', ['-Ao', 'pid=,command='], { maxBuffer: 1 << 26 })
	} catch {
		return out
	}
	for (const line of text.split('\n')) {
		const m = /^\s*(\d+)\s+(.*)$/.exec(line)
		if (m) out.set(Number(m[1]), m[2])
	}
	return out
}

/**
 * Every terminal whose foreground is a bare shell. Empty on Windows: no ttys, and the
 * "is it safe to type here" question is answered by the terminal layer there.
 */
export function idleTtys(deps?: Deps): Set<string> {
	const { os, run } = pick(deps)
	const idle = new Set<string>()
	if (os === 'win32') return idle
	const fg = new Map<string, string[]>()
	for (const line of quiet(run, 'ps', ['-axo', 'tty=,stat=,comm=']).split('\n')) {
		const [tty, stat, ...comm] = line.trim().split(/\s+/)
		if (!tty || tty === '??' || !stat?.includes('+')) continue
		fg.set(tty, [...(fg.get(tty) ?? []), comm.join(' ')])
	}
	for (const [tty, comms] of fg) if (comms.every((c) => /^(zsh|bash|fish|sh)$/.test(path.basename(c.replace(/^-/, ''))))) idle.add(tty)
	return idle
}

/** The blocking table on Windows, for the few button-press callers below. */
const winNow = (win: WinProcs): Table | undefined => win.now()

/**
 * A pid's parent and that parent's command line, for the stop button. Blocking — about
 * 10ms with `ps`, and on Windows one PowerShell snapshot (see winprocs.ts for its cost).
 */
export function parentOf(pid: number, deps?: Deps): { pid: number; command: string } | null {
	const { os, run, win } = pick(deps)
	if (os === 'win32') {
		const t = winNow(win)
		const ppid = t?.get(pid)?.ppid
		// pid 0 is the System Idle Process; nothing there is ours to signal
		if (!t || !ppid) return null
		return { pid: ppid, command: t.get(ppid)?.command ?? '' }
	}
	try {
		const ppid = Number(run('/bin/ps', ['-o', 'ppid=', '-p', String(pid)]).trim())
		if (!Number.isInteger(ppid) || ppid <= 1) return null
		return { pid: ppid, command: run('/bin/ps', ['-o', 'command=', '-p', String(ppid)]).trim() }
	} catch {
		return null
	}
}

const winCommands = new Map<string, string>()

/** One pid's command line, blocking. `''` when it cannot be read. */
export function commandOf(pid: string, deps?: Deps): string {
	const { os, run, win } = pick(deps)
	if (os === 'win32') {
		// Remembered per pid: a room open while the service holds the port asks about the
		// same holder on every retry, and each blocking snapshot is a PowerShell start
		// (0.5-1 s, winprocs.ts) on the event loop (review). A pid's command line does not
		// change while it lives; a pid reused by another process is rare enough, and the
		// cost of a stale answer here is one wrong "who holds the port" message.
		const hit = winCommands.get(pid)
		if (hit !== undefined) return hit
		const cmd = winNow(win)?.get(Number(pid))?.command ?? ''
		if (cmd) {
			if (winCommands.size >= 64) winCommands.clear()
			winCommands.set(pid, cmd)
		}
		return cmd
	}
	return quiet(run, '/bin/ps', ['-o', 'command=', '-p', pid])
}

/**
 * Who is listening on a TCP port, if anyone — by pid, because a port probe cannot tell
 * the service from an interactive room on the same port (MISTAKES.md: "Reporting that a
 * service started"). Windows: `netstat -ano` and `tasklist`, both native executables with
 * no PowerShell start-up, so this stays cheap enough for the service switch's wait loop.
 */
export function portListener(port: number, deps?: Deps): { pid: string; cmd: string } | null {
	const { os, run } = pick(deps)
	if (os === 'win32') {
		const pid = parseNetstat(quiet(run, 'netstat', ['-ano']), port)
		if (pid === null) return null
		const cmd = parseTasklist(quiet(run, 'tasklist', ['/fi', `PID eq ${pid}`, '/fo', 'csv', '/nh']), pid)
		return { pid: String(pid), cmd: cmd ?? 'something' }
	}
	try {
		const out = run(lsof(os), ['-nP', `-iTCP:${port}`, '-sTCP:LISTEN', '-F', 'pc'])
		// -F pc emits `p<pid>` then `c<command>` on separate lines.
		const pid = /^p(\d+)/m.exec(out)?.[1]
		const cmd = /^c(.+)/m.exec(out)?.[1]
		return pid ? { pid, cmd: cmd ?? 'something' } : null
	} catch {
		// lsof missing, or nothing listening — both mean "no known holder".
		return null
	}
}

/**
 * Every file the named processes hold open, as lsof's `-Fn` text, or `null` when that
 * cannot be asked — which the Codex lock sweep treats as "judge nothing".
 *
 * Windows has no lsof and its equivalent (a handle enumeration) needs Sysinternals or
 * admin rights, so it answers `null`. Codex's lock is an advisory flock on Unix, and on
 * Windows the same Rust call becomes a mandatory LockFileEx that a probe could only test
 * by trying to take it — racing the owner — so no probe is attempted. Unswept means shown.
 */
export function openFiles(command: string, deps?: Deps): string | null {
	const { os, run } = pick(deps)
	if (os === 'win32') return null
	try {
		return run(lsof(os), ['-c', command, '-Fn'], { timeout: 5000, maxBuffer: 4 << 20 })
	} catch (e) {
		// lsof exits non-zero when it finds nothing, which is a real answer: no such
		// process has anything open. Anything else is a failure to ask.
		const out = (e as { stdout?: unknown }).stdout
		return typeof out === 'string' ? out : null
	}
}
