/**
 * Which Qwen Code sessions are running, from the registry Qwen Code keeps itself.
 *
 * Every Qwen Code process writes `~/.qwen/sessions/<pid>.json` or `<pid>-<hex>.json`:
 *
 *   { "schemaVersion": 1, "pid": 23568, "procStart": null, "sessionId": "fb27e76f-…",
 *     "cwd": "C:\\…\\scratch", "name": "scratch-23", "startedAt": 1797278245485,
 *     "qwenVersion": "0.30.0", "kind": "tui" }
 *
 * `kind` is `tui` for `qwen` in a terminal and `serve` for `qwen serve`, the Web Shell the
 * Qwen4 app opens in its own window. Only a `tui` session has a terminal to type into.
 *
 * **The files outlive their processes.** On the machine this was written on, all ten files
 * present named pids that were no longer running, so existence says nothing: the pid has to
 * be alive, and has to be the process that wrote the file.
 *
 * **A reused pid is caught by start time, one way round.** `procStart` is null on Windows,
 * so the only stamp is `startedAt` — when the SESSION began, which can be long after the
 * process did (resume one, or start a new conversation in a running process). Comparing the
 * two for closeness is the mistake MISTAKES.md records under "A running session vanished":
 * it dropped a live resumed session. What does hold is the order: the process that wrote
 * the file began no later than the session did. Measured on a live session: process created
 * 12:57:24, `startedAt` 12:57:25. A recycled pid belongs to a process that started AFTER.
 */
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { describe } from '../../platform/processes.ts'

export type QwenEntry = {
	pid: number
	sessionId: string
	cwd: string
	name?: string
	startedAt: number
	kind: 'tui' | 'serve' | string
	qwenVersion?: string
	/** How many live processes have this conversation open; set by `liveQwen`. More than one
	 *  means it is forking (see there). */
	holders?: number
}

/** Where Qwen Code keeps its state. A parameter everywhere below, so tests never read it. */
export const qwenHome = () => path.join(os.homedir(), '.qwen')

/**
 * Slack on "started no later than the session". A start time read from `ps` has
 * one-second resolution and the registry's `startedAt` is milliseconds, so a process can
 * read as starting up to a second after its own session. Ten is that with room for a slow
 * machine, and still far below how soon a recycled pid normally comes round.
 */
export const START_SLACK_MS = 10_000

export type Deps = {
	alive?: (pid: number) => boolean
	/** When the pid started, epoch ms; `null` not running; `undefined` not known yet. */
	started?: (pid: number, since: number) => number | null | undefined
}

const isAlive = (pid: number) => {
	try {
		process.kill(pid, 0)
		return true
	} catch (e) {
		return (e as NodeJS.ErrnoException).code === 'EPERM'
	}
}

const startedOf = (pid: number, since: number) => {
	const p = describe(pid, since)
	return p === undefined ? undefined : p === null ? null : p.started
}

/** One registry file, or null when it is not one: wrong shape, or unreadable. */
export function parseEntry(text: string): QwenEntry | null {
	let d: Record<string, unknown>
	try {
		d = JSON.parse(text)
	} catch {
		return null
	}
	if (!d || typeof d !== 'object') return null
	const pid = d.pid
	const id = d.sessionId
	if (typeof pid !== 'number' || !Number.isInteger(pid) || pid <= 0) return null
	if (typeof id !== 'string' || !id) return null
	return {
		pid,
		sessionId: id,
		cwd: typeof d.cwd === 'string' ? d.cwd : '',
		...(typeof d.name === 'string' && d.name ? { name: d.name } : {}),
		startedAt: typeof d.startedAt === 'number' ? d.startedAt : 0,
		kind: typeof d.kind === 'string' ? d.kind : 'tui',
		...(typeof d.qwenVersion === 'string' ? { qwenVersion: d.qwenVersion } : {}),
	}
}

/**
 * Whether an entry's process is the live one that wrote it.
 *
 * Not known yet (Windows takes its process table in the background) counts as live:
 * showing a session that has just ended is a much smaller wrong than hiding one that has
 * not — the rule MISTAKES.md arrived at for Codex.
 */
export function isLive(e: QwenEntry, deps: Deps = {}): boolean {
	if (!(deps.alive ?? isAlive)(e.pid)) return false
	if (!e.startedAt) return true
	const started = (deps.started ?? startedOf)(e.pid, e.startedAt)
	if (started === undefined) return true
	if (started === null) return false
	return started <= e.startedAt + START_SLACK_MS
}

/**
 * Every live session, one per session id.
 *
 * One id in two LIVE files means one conversation open in two processes at once — a
 * terminal and the Qwen4 app's Web Shell, say. Measured: neither locks the conversation or
 * re-reads it while open, so each carries on from its own copy and the transcript forks.
 * The row is the terminal's when there is one (that is the one with a pane to read and type
 * into), and `holders` says how many processes have it, so the row can warn.
 */
export function liveQwen(home = qwenHome(), deps: Deps = {}): QwenEntry[] {
	const dir = path.join(home, 'sessions')
	let files: string[]
	try {
		files = fs.readdirSync(dir)
	} catch {
		return []
	}
	const byId = new Map<string, QwenEntry>()
	for (const f of files) {
		if (!/^\d+(-[0-9a-f]+)?\.json$/i.test(f)) continue
		let text: string
		try {
			text = fs.readFileSync(path.join(dir, f), 'utf8')
		} catch {
			continue
		}
		const e = parseEntry(text)
		if (!e || !isLive(e, deps)) continue
		const had = byId.get(e.sessionId)
		const holders = (had?.holders ?? 0) + 1
		// A terminal over a Web Shell; between two of a kind, the newer.
		const rank = (x: QwenEntry) => (x.kind === 'tui' ? 1 : 0)
		const better = !had || rank(e) > rank(had) || (rank(e) === rank(had) && e.startedAt > had.startedAt)
		byId.set(e.sessionId, { ...(better ? e : had!), holders })
	}
	return [...byId.values()]
}
