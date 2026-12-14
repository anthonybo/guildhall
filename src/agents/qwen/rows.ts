/**
 * Qwen Code's sessions, as rows.
 *
 * Which sessions are running comes from its registry (registry.ts), what each is doing from
 * its transcript (transcript.ts), and which pane it is in from the terminal hosts: herdr's
 * Qwen integration reports the session id of the Qwen Code in each pane, so the caller's
 * id lookup finds the seat. Measured: the id herdr reported for a scratch pane was exactly
 * the `sessionId` in that process's registry file.
 */
import fs from 'node:fs'
import path from 'node:path'
import type { Session, State } from '../../data/types.ts'
import { DONE_WINDOW, ZOMBIE_WINDOW } from '../../data/score.ts'
import { firstSentence } from '../../data/describe.ts'
import { hostOf, paneOf, type Seat } from '../../terminal/index.ts'
import type { Poll, Rows } from '../types.ts'
import { liveQwen, qwenHome, type QwenEntry } from './registry.ts'
import { chosenTitle, digestOf, emptyDigest, keepDigests, since, titleInfo, transcriptOf, workOf, type QwenDigest } from './transcript.ts'
import { homeName, shortTitle } from '../name.ts'
import { qwenWaiting } from './screen.ts'

/** What can be known about one session on this poll. */
export type Signals = {
	d: QwenDigest
	/** The host's own verdict on the pane, when it has one (herdr's agent_status). */
	status?: string
	/** The screen shows a dialog waiting for someone (screen.ts). */
	waiting: boolean
	now: number
	/** Since anything last happened: the newest record, or the session's start. */
	stale: number
}

/**
 * Whose turn it is.
 *
 * The screen outranks the transcript for "waiting for you", because a tool waiting to be
 * allowed and a tool running look the same in the file: a call with no result yet. The
 * transcript decides working against idle, since herdr's verdict is missing on Windows.
 */
export function stateOf(s: Signals): State {
	if (s.d.failed) return 'error'
	if (s.waiting || s.status === 'blocked') return 'needs'
	if (s.status === 'working') return 'working'
	if (s.status === 'done') return 'review'
	const busy = s.d.open.size > 0 || s.d.pending.size > 0
	// A session killed mid-turn leaves its last request open forever, so busy needs the
	// file to be moving too — the same window Claude's state uses for the same problem.
	if (s.status !== 'idle' && busy && s.stale < ZOMBIE_WINDOW) return 'working'
	return s.stale < DONE_WINDOW ? 'done' : 'parked'
}

export type ReadScreen = (seat: Seat) => Promise<string | null>

const readScreen: ReadScreen = async (seat) => {
	const pane = paneOf(seat)
	const host = pane && hostOf(pane.host)
	if (!pane || !host) return null
	const r = await host.text(pane, 40)
	return r.ok ? (r.text ?? '') : null
}

/**
 * Whether each pane is showing a dialog, read off its screen in the background.
 *
 * Only while a call is pending: a dialog asking to allow a tool can only be up while a
 * call has no result, so a session that is thinking, idle or finished costs nothing. Each
 * read is a CLI call (herdr's `pane read`), at most one per session per `gap`, and the
 * answer is used on the next poll — `collect()` must never wait on a process.
 */
export class Screens {
	private verdict = new Map<string, boolean>()
	private asked = new Map<string, number>()
	private busy = new Set<string>()
	constructor(
		private read: ReadScreen = readScreen,
		private gap = 2000,
	) {}

	waiting(id: string, seat: Seat | undefined, pending: boolean, now: number): boolean {
		if (!seat || !pending) {
			this.verdict.delete(id)
			this.asked.delete(id)
			return false
		}
		if (!this.busy.has(id) && now - (this.asked.get(id) ?? -Infinity) >= this.gap) {
			this.asked.set(id, now)
			this.busy.add(id)
			this.read(seat)
				.then((text) => {
					if (text !== null) this.verdict.set(id, qwenWaiting(text))
				})
				.catch(() => {})
				.finally(() => this.busy.delete(id))
		}
		return this.verdict.get(id) ?? false
	}

	/** Forget sessions that ended. */
	keep(ids: Set<string>) {
		for (const k of this.verdict.keys()) if (!ids.has(k)) this.verdict.delete(k)
		for (const k of this.asked.keys()) if (!ids.has(k)) this.asked.delete(k)
	}
}

const screens = new Screens()

/** What the row says it is doing. */
function doing(d: QwenDigest, state: State, kind: string): { doing: string; short: string } {
	const tool = [...d.pending.values()].at(-1)
	if (state === 'needs') return { doing: tool ? `waiting for you to allow ${tool}` : 'waiting for you', short: 'needs you' }
	if (state === 'working') return tool ? { doing: `running ${tool}`, short: tool } : { doing: 'thinking', short: 'thinking' }
	if (state === 'error') return { doing: 'the last turn failed — is the model server running?', short: 'failed' }
	// The Qwen4 app's Web Shell has no terminal, so say where to answer it.
	return kind === 'serve' ? { doing: 'in the Qwen4 app', short: 'Qwen4 app' } : { doing: '', short: '' }
}

/**
 * The context window Qwen Code gives its model: `generationConfig.contextWindowSize` on the
 * provider entry whose id is the configured `model.name`, in `~/.qwen/settings.json`. Read
 * at most once a minute. Without one, Qwen Code's own default for an unknown OpenAI-style
 * model is not something this can see, so the scale falls back to 128K tokens.
 */
export const DEFAULT_WINDOW = 131_072
let windowCache: { home: string; at: number; size: number } | null = null

export function windowOf(home: string, now = Date.now()): number {
	if (windowCache && windowCache.home === home && now - windowCache.at < 60_000) return windowCache.size
	let size = DEFAULT_WINDOW
	try {
		const s = JSON.parse(fs.readFileSync(path.join(home, 'settings.json'), 'utf8')) as {
			model?: { name?: string }
			modelProviders?: Record<string, { id?: string; generationConfig?: { contextWindowSize?: number } }[]>
		}
		const want = s.model?.name
		for (const list of Object.values(s.modelProviders ?? {})) {
			const hit = Array.isArray(list) ? list.find((p) => p?.id === want) : undefined
			const n = hit?.generationConfig?.contextWindowSize
			if (typeof n === 'number' && n > 0) size = n
		}
	} catch {}
	windowCache = { home, at: now, size }
	return size
}

export type Deps = { home?: string; live?: (home: string) => QwenEntry[]; screens?: Screens }

export function qwenRows({ now, tabs }: Poll, deps: Deps = {}): Rows {
	const home = deps.home ?? qwenHome()
	const scr = deps.screens ?? screens
	const live = (deps.live ?? liveQwen)(home)
	const files = new Set<string>()
	const rows: Session[] = live.map((e) => {
		const file = transcriptOf(home, e.sessionId, now)
		if (file) files.add(file)
		// Only what this process can still be doing: a call or request from before it started was
		// made by a process that is gone (killed mid-command, then resumed) and never got a result.
		// Two seconds of slack for the registry stamping its start a moment after the process began.
		const all = (file && digestOf(file)) || emptyDigest()
		const d = e.startedAt > 0 ? since(all, e.startedAt - 2000) : all
		const seat = tabs.get(e.sessionId)
		// Rounded: every other session's `stale` is an integer, and the stream's change
		// guard strips `"stale":\d+` (see codex/sessions.ts on the same point).
		const stale = Math.round(now - (d.lastTs || e.startedAt || now))
		// The Web Shell is never seated, so it is never read; only a terminal can show a dialog.
		const waiting = e.kind === 'tui' && scr.waiting(e.sessionId, seat, d.pending.size > 0, now)
		const state = stateOf({ d, ...(seat?.status ? { status: seat.status } : {}), waiting, now, stale })
		const base = path.basename(e.cwd) || 'qwen'
		// The best name first: a title somebody (or the model) chose in Qwen Code, which the
		// Qwen4 app shows too — it keeps no names of its own, it reads this same file. Else, for
		// a session in the home folder, the subfolder its writes went to, then the opening line.
		const t = file ? titleInfo(file) : { text: '', source: '' }
		const chosen = chosenTitle(t)
		const said = t.text || e.name || ''
		const proj = homeName(e.cwd, { work: chosen ? shortTitle(chosen, 40) : workOf(d), title: firstSentence(said) }, base)
		// `said` is the title file's text, so a chosen name is already in it.
		const title = said || proj
		return {
			id: e.sessionId,
			pid: e.pid,
			name: chosen || proj,
			proj,
			cwd: e.cwd,
			state,
			...(state === 'needs' ? { waitingFor: 'allow a tool, or answer a question' } : {}),
			stale,
			title: firstSentence(title) || proj,
			// Open in two processes is the one thing worth more than what it is doing: each side
			// carries on from its own copy and the conversation forks (registry.ts, liveQwen).
			...((e.holders ?? 1) > 1 ? { doing: 'open in two places at once — close one before replying, or the conversation forks', short: 'open twice' } : doing(d, state, e.kind)),
			last: firstSentence(d.text),
			ctxUsed: d.ctxUsed,
			ctxLimit: Math.max(windowOf(home, now), d.ctxUsed),
			unread: false,
			// Claude's tool names drive the monitor tint; nothing honest maps onto Qwen's yet.
			toolKind: 'think',
			turns: d.turns,
			// Unranked, as Codex is: level and XP come from Claude's transcript ledger.
			level: 1,
			xp: 0,
			palette: 0,
			hueShift: 0,
			agent: 'qwen',
		}
	})
	keepDigests(files)
	scr.keep(new Set(live.map((e) => e.sessionId)))
	// Stable order, project then id, as Codex does: it decides how new ones are dealt.
	rows.sort((a, b) => a.cwd.localeCompare(b.cwd) || a.id.localeCompare(b.id))
	return { rows, deal: rows.map((s) => s.id) }
}
