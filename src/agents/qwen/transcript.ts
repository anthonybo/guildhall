/**
 * Reading a Qwen Code conversation: where it is, what it is doing now, and its history.
 *
 * A session's transcript is `~/.qwen/projects/<slug>/chats/<sessionId>.jsonl`, one record
 * per line, with the session's title beside it in `<sessionId>.title.json`. The records
 * use Gemini-style `message.parts` rather than Claude's content blocks:
 *
 *   user         { type: "user", provenance: "real_user", message: { role: "user", parts: [{ text }] } }
 *   assistant    { type: "assistant", message: { role: "model", parts: [{ text, thought? }, { functionCall: { id, name, args } }] } }
 *   tool_result  { type: "tool_result", message: { parts: [{ functionResponse: { id, name, response } }] },
 *                  toolCallResult: { callId, status: "success" | "error", resultDisplay } }
 *   system       { type: "system", subtype: "ui_telemetry", systemPayload: { uiEvent: { kind: "request",
 *                  executionId, phase: "started" | "ended" } } }, and others nothing here needs
 *
 * Shapes are Qwen Code 0.29–0.30's, read from the files on the machine this was written on;
 * anything may be missing and is treated as not known.
 */
import fs from 'node:fs'
import path from 'node:path'
import { CAP, clip, type Entry } from '../../data/history.ts'

/** What the row needs, folded out of the records read so far. */
export type QwenDigest = {
	/** Prompts you sent. */
	turns: number
	/** The newest thing the model said, not counting its thinking. */
	text: string
	/** Calls made and not answered yet, by id: the tool is running or waiting to be allowed. */
	pending: Map<string, string>
	/** Requests to the model started and not ended, by execution id. */
	open: Set<string>
	/** When each pending call or open request was made, by id: one made before the current
	 *  Qwen Code process started belongs to a process that is gone, so it is not running. */
	at: Map<string, number>
	/** Housekeeping requests (a `subagentId`) whose response has not arrived: kept only to
	 *  tell their token counts apart from the session's, and dropped when it does. */
	background: Set<string>
	/** The prompt size of the newest model reply: how full the context is. */
	ctxUsed: number
	/** The newest record's time, epoch ms. */
	lastTs: number
	/** The last turn ended in an error (the model server down, say). */
	failed: boolean
	/** Files written or edited, counted by the subfolder of the session's folder they are in:
	 *  what the session works on, for naming one that runs in the home folder (agents/name.ts). */
	work: Map<string, number>
}

export const emptyDigest = (): QwenDigest => ({ turns: 0, text: '', pending: new Map(), open: new Set(), at: new Map(), background: new Set(), ctxUsed: 0, lastTs: 0, failed: false, work: new Map() })

/**
 * The digest with only what the current process can still be doing: calls and requests made
 * since `since` (its start). Measured on the PC: a Qwen Code killed mid-command and resumed
 * left that call with no result for good — the resumed session showed it as interrupted and
 * sat idle, while the row said "running run_shell_command" from the dead process's call.
 * An entry with no recorded time is kept: not knowing is not evidence that it ended.
 */
export function since(d: QwenDigest, t: number): QwenDigest {
	const live = (id: string) => (d.at.get(id) ?? Infinity) >= t
	return { ...d, pending: new Map([...d.pending].filter(([id]) => live(id))), open: new Set([...d.open].filter(live)) }
}

/** Qwen Code's tools that write a file, by the names its transcripts record (0.29–0.30). */
const WRITES = new Set(['write_file', 'edit', 'replace'])

/**
 * The first folder under `cwd` that `file` is in, or undefined when it is not under it or
 * sits in it directly. Compared as text with either separator, because the paths are the
 * machine's (Windows ones on Windows) and the tests run everywhere.
 */
export function subfolder(cwd: string, file: string): string | undefined {
	const norm = (p: string) => p.replace(/\\/g, '/').replace(/\/+$/, '')
	const fold = (p: string) => (/^[a-z]:\//i.test(p) ? p.toLowerCase() : p)
	const base = norm(cwd)
	const f = norm(file)
	if (!base || !fold(f).startsWith(fold(base) + '/')) return undefined
	const rest = f.slice(base.length + 1).split('/')
	return rest.length >= 2 && rest[0] && !rest[0].startsWith('.') ? rest[0] : undefined
}

/** Where most of a session's writes went, if anywhere. */
export function workOf(d: QwenDigest): string | undefined {
	let best: string | undefined
	let most = 0
	for (const [k, n] of d.work) if (n > most) ((best = k), (most = n))
	return best
}

type Rec = {
	type?: string
	subtype?: string
	timestamp?: string
	provenance?: string
	cwd?: string
	message?: { role?: string; parts?: unknown[] }
	toolCallResult?: { callId?: string; status?: string; resultDisplay?: unknown }
	usageMetadata?: { promptTokenCount?: number }
	systemPayload?: { uiEvent?: Record<string, unknown>; state?: string }
}
type Part = { text?: string; thought?: boolean; functionCall?: { id?: string; name?: string; args?: Record<string, unknown> }; functionResponse?: { id?: string; name?: string; response?: unknown } }

const partsOf = (r: Rec): Part[] => (Array.isArray(r.message?.parts) ? (r.message!.parts as Part[]) : [])

/** Fold one record into the digest. Exported for the tests, which feed records directly. */
export function fold(d: QwenDigest, r: Rec): void {
	const ts = typeof r.timestamp === 'string' ? Date.parse(r.timestamp) : NaN
	if (!Number.isNaN(ts)) d.lastTs = Math.max(d.lastTs, ts)
	if (r.type === 'user' && r.provenance === 'real_user') {
		d.turns++
		d.failed = false
	} else if (r.type === 'assistant') {
		for (const p of partsOf(r)) {
			const fc = p.functionCall
			if (fc && WRITES.has(String(fc.name)) && typeof fc.args?.file_path === 'string' && typeof r.cwd === 'string') {
				const sub = subfolder(r.cwd, fc.args.file_path)
				if (sub) d.work.set(sub, (d.work.get(sub) ?? 0) + 1)
			}
			if (p.functionCall?.id) {
				d.pending.set(p.functionCall.id, String(p.functionCall.name ?? 'tool'))
				if (!Number.isNaN(ts)) d.at.set(p.functionCall.id, ts)
			} else if (typeof p.text === 'string' && !p.thought && p.text.trim()) d.text = p.text.trim()
		}
		if (typeof r.usageMetadata?.promptTokenCount === 'number') d.ctxUsed = r.usageMetadata.promptTokenCount
	} else if (r.type === 'tool_result') {
		const done = (id: string) => (d.pending.delete(id), d.at.delete(id))
		for (const p of partsOf(r)) if (p.functionResponse?.id) done(p.functionResponse.id)
		if (r.toolCallResult?.callId) done(r.toolCallResult.callId)
	} else if (r.type === 'system' && r.subtype === 'ui_telemetry') {
		const e = r.systemPayload?.uiEvent ?? {}
		// A request with a `subagentId` is Qwen Code's own housekeeping, not the session's
		// turn: measured, every turn is followed by `managed-auto-memory-extractor-…`
		// requests while the screen already shows the idle composer. Counting them read a
		// finished session as working, and their prompt size (6,566 against the turn's
		// 10,583) as the session's context.
		if (e.kind === 'request' && typeof e.executionId === 'string') {
			if (e.subagentId) {
				if (e.phase === 'started') d.background.add(e.executionId)
			} else if (e.phase === 'started') {
				d.open.add(e.executionId)
				if (!Number.isNaN(ts)) d.at.set(e.executionId, ts)
			} else if (e.phase === 'ended') {
				d.open.delete(e.executionId)
				d.at.delete(e.executionId)
			}
		}
		if (e['event.name'] === 'qwen-code.api_response' && typeof e.input_token_count === 'number') {
			const ex = typeof e.execution_id === 'string' ? e.execution_id : ''
			if (d.background.has(ex)) d.background.delete(ex)
			else d.ctxUsed = e.input_token_count
		}
	} else if (r.type === 'system' && r.subtype === 'turn_result') {
		d.failed = r.systemPayload?.state === 'error'
		// A turn that ended is not still asking the model anything, whatever was left open.
		for (const id of d.open) d.at.delete(id)
		d.open.clear()
	}
}

/**
 * The digest of a transcript, read incrementally: each poll parses only what was appended
 * since the last, so a long conversation costs its full read once (a 3MB chat here) and
 * nothing after. A file that shrank was replaced, and is read again from the start.
 */
const cache = new Map<string, { size: number; d: QwenDigest }>()

export function digestOf(file: string): QwenDigest | null {
	let size: number
	try {
		size = fs.statSync(file).size
	} catch {
		return null
	}
	let hit = cache.get(file)
	if (!hit || size < hit.size) hit = { size: 0, d: emptyDigest() }
	if (size > hit.size) {
		let buf: Buffer
		try {
			const fd = fs.openSync(file, 'r')
			try {
				buf = Buffer.alloc(size - hit.size)
				fs.readSync(fd, buf, 0, buf.length, hit.size)
			} finally {
				fs.closeSync(fd)
			}
		} catch {
			return hit.size ? hit.d : null
		}
		// Only whole lines: a line still being written is read next time, complete.
		const end = buf.lastIndexOf(10) + 1
		for (const line of buf.subarray(0, end).toString('utf8').split('\n')) {
			if (!line.trim()) continue
			try {
				fold(hit.d, JSON.parse(line))
			} catch {}
		}
		hit = { size: hit.size + end, d: hit.d }
	}
	cache.set(file, hit)
	return hit.d
}

/** Drop digests for files no longer wanted; this program is left running for days. */
export function keepDigests(files: Set<string>) {
	for (const k of cache.keys()) if (!files.has(k)) cache.delete(k)
}

/**
 * The title Qwen Code keeps beside the transcript, `<id>.title.json`, and where it came from.
 *
 * `source` is "prompt" when the title is only the conversation's opening line, cut short —
 * what every session starts with. A name somebody chose (`/rename <name>`) or one the model
 * picked (`/rename --auto`) carries another source ("user", "manual", "model", "auto" in
 * Qwen Code 0.30's source), and is the best name a session has: the Qwen4 app shows this same
 * file, so all three front ends then agree.
 *
 * Re-read only when the file's modification time moves: one stat per session per poll.
 */
export type Title = { text: string; source: string }
const titles = new Map<string, { mtime: number; t: Title }>()

export function titleInfo(file: string): Title {
	const at = file.replace(/\.jsonl$/, '.title.json')
	let mtime: number
	try {
		mtime = fs.statSync(at).mtimeMs
	} catch {
		titles.delete(at)
		return { text: '', source: '' }
	}
	const hit = titles.get(at)
	if (hit && hit.mtime === mtime) return hit.t
	let t: Title = { text: '', source: '' }
	try {
		const raw = JSON.parse(fs.readFileSync(at, 'utf8')) as { displayName?: unknown; source?: unknown }
		t = { text: typeof raw.displayName === 'string' ? raw.displayName.trim() : '', source: typeof raw.source === 'string' ? raw.source : '' }
	} catch {}
	titles.set(at, { mtime, t })
	return t
}

/** The title, whatever its source. */
export const titleOf = (file: string): string => titleInfo(file).text

/** A title somebody or the model chose, as opposed to the opening line standing in for one. */
export const chosenTitle = (t: Title): string => (t.text && t.source && t.source !== 'prompt' ? t.text : '')

/**
 * Where each session's transcript is. The project slug is Qwen Code's own and not worth
 * re-deriving — some directories carry a hash suffix — so the chats directories are
 * listed and the answer kept. An id not found is looked for again at most every ten
 * seconds, not every poll: a session writes its transcript only once something is said.
 */
const found = new Map<string, string>()
let lastWalk = -Infinity
export const WALK_GAP_MS = 10_000

export function transcriptOf(home: string, id: string, now = Date.now()): string | null {
	const known = found.get(id)
	if (known && fs.existsSync(known)) return known
	if (now - lastWalk < WALK_GAP_MS) return null
	lastWalk = now
	let projects: string[] = []
	try {
		projects = fs.readdirSync(path.join(home, 'projects'))
	} catch {
		return null
	}
	for (const p of projects) {
		const chats = path.join(home, 'projects', p, 'chats')
		let names: string[]
		try {
			names = fs.readdirSync(chats)
		} catch {
			continue
		}
		// `<id>.jsonl` only: the `<id>.ledger.jsonl` beside it is the Web Shell's prompt log.
		for (const n of names) if (/^[\w-]+\.jsonl$/.test(n)) found.set(n.slice(0, -6), path.join(chats, n))
	}
	return found.get(id) ?? null
}

/** Only for tests, which need each case to start from nothing. */
export function resetQwenTranscripts() {
	cache.clear()
	found.clear()
	titles.clear()
	lastWalk = -Infinity
}

/**
 * Flatten one record into display entries, in the shape the history view already draws
 * for Claude Code: your words, the model's thinking and prose, each tool call with its
 * subject and the change it made, and each result folded under its call by id.
 */
export function entriesOf(rec: unknown, line = -1): Entry[] {
	const r = rec as Rec
	const at = typeof r.timestamp === 'string' ? r.timestamp : ''
	if (r.type === 'user' && r.provenance === 'real_user') {
		const text = partsOf(r)
			.map((p) => (typeof p.text === 'string' ? p.text : ''))
			.join('\n')
			.trim()
		if (!text) return []
		return [{ at, role: 'user', kind: 'text', text: clip(text, CAP.text), ...(line >= 0 ? { line } : {}), ...(r.subtype === 'mid_turn_user_message' ? { queued: true as const } : {}) }]
	}
	if (r.type === 'assistant') {
		const out: Entry[] = []
		for (const p of partsOf(r)) {
			if (p.functionCall) {
				const a = p.functionCall.args ?? {}
				const subject = a.file_path ?? a.path ?? a.command ?? a.pattern ?? a.url ?? a.description ?? ''
				const before = typeof a.old_string === 'string' ? a.old_string : undefined
				const after = typeof a.new_string === 'string' ? a.new_string : typeof a.content === 'string' ? a.content : undefined
				out.push({
					at,
					role: 'assistant',
					kind: 'tool',
					tool: String(p.functionCall.name ?? 'tool'),
					text: clip(String(subject), CAP.tool),
					...(p.functionCall.id ? { id: p.functionCall.id } : {}),
					...(before ? { before: clip(before, CAP.before) } : {}),
					...(after ? { after: clip(after, CAP.after) } : {}),
				})
			} else if (typeof p.text === 'string' && p.text.trim()) {
				out.push(p.thought ? { at, role: 'assistant', kind: 'thinking', text: clip(p.text.trim(), CAP.thinking) } : { at, role: 'assistant', kind: 'text', text: clip(p.text.trim(), CAP.text) })
			}
		}
		return out
	}
	if (r.type === 'tool_result') {
		const res = r.toolCallResult
		const fr = partsOf(r).find((p) => p.functionResponse)?.functionResponse
		const call = res?.callId ?? fr?.id
		// The words to show. `resultDisplay` is a string for some tools and an object for
		// others — measured on 0.30.0: a `shell_result` with `output`, or a `fileDiff` — so
		// fall back to what the tool told the model, which is always text.
		const display = res?.resultDisplay as { output?: unknown } | string | undefined
		const said = fr?.response as { output?: unknown; error?: unknown } | undefined
		const pick = [typeof display === 'string' ? display : display?.output, said?.output, said?.error].find((x) => typeof x === 'string' && x.trim())
		const shown = typeof pick === 'string' ? pick : ''
		const failed = res?.status === 'error'
		if (!shown.trim() && !failed) return []
		return [{ at, role: 'user', kind: 'result', text: clip(shown.trim(), CAP.result), ...(call ? { for: call } : {}), ...(failed ? { error: true as const } : {}) }]
	}
	return []
}
