/**
 * herdr (https://herdr.dev) behind the `Host` interface: a terminal multiplexer for coding
 * agents on the Mac and Linux, Windows in beta.
 *
 * Everything goes through the CLI (see cli.ts). Ids are herdr's own — workspace `w1`, pane
 * `w1:p1` — and the clients hand them back unread. A screen is read as ANSI text and
 * converted to cmux's grid (ansigrid.ts), so neither client needs a second renderer.
 *
 * Not offered, because herdr's CLI has no way to do them: `click` (no mouse input), `fit`
 * and `reveal` (herdr sizes a pane itself and draws it whether or not it is on screen).
 */
import { ansiGrid } from '../ansigrid.ts'
import { threadIdByName } from '../../agents/codex/names.ts'
import { type Host, type KeyName, type PaneRef, type Result, type Snapshot, emptySnapshot } from '../host.ts'
import { type Out, type Runner, cliRunner, findHerdr, result } from './cli.ts'
import { type HProcs, type HSession, type HWorkspace, type Memory, type Size, buildSnapshot, claudeHint, idleShell, newMemory } from './model.ts'

export type HerdrOptions = {
	/** The CLI. Default: the real binary from `findHerdr()`. */
	run?: Runner
	/** Whether herdr is installed at all, asked again after `ABSENT_MS`. Default: `findHerdr`. */
	installed?: () => boolean
	now?: () => number
	wait?: (ms: number) => Promise<void>
}

/**
 * A refresh is one `api snapshot` plus a `pane process-info` per pane whose processes
 * matter: herdr's snapshot carries no processes and no call lists them for every pane.
 * Each is a process spawn, which measured ~11 cpu-ms from node (parent and child, at load
 * ~20) against ~2ms the CLI itself takes, so asking every pane every time cost 66 cpu-ms
 * per refresh with just 4 panes. Hence never more often than the poll that reads it
 * (collect() runs every 2s), only while something calls `snapshot()`, and only the panes
 * that can answer a question (see refresh).
 */
export const REFRESH_MS = 2000
/** A pane's processes are re-asked at least this often even when herdr's view of it has
 *  not changed, so a pid can never be stale for longer. */
export const PROCS_MAX_AGE_MS = 30_000
/** herdr absent or its server not running: say so quietly and ask again a minute later,
 *  rather than spawning a failing process every poll on every Mac that only has cmux. */
export const ABSENT_MS = 60_000

/** herdr's key names for ours. All ten were sent to a scratch pane running a raw-mode
 *  echo and arrived as the expected bytes; with the kitty keyboard protocol on, as Claude
 *  Code turns it on, ctrl+enter arrived as `ESC[13;5u` and shift+tab as `ESC[9;2u` — herdr
 *  encodes a key the way the program asked, as cmux's send_key does. */
const KEYS: Record<KeyName, string> = {
	up: 'up',
	down: 'down',
	enter: 'enter',
	escape: 'esc',
	'ctrl+enter': 'ctrl+enter',
	'shift+tab': 'shift+tab',
	'ctrl+b': 'ctrl+b',
	'ctrl+o': 'ctrl+o',
	'ctrl+u': 'ctrl+u',
	tab: 'tab',
}

/** An id safe to put on a command line: herdr's ids are opaque, so this checks the
 *  character set rather than the `w1:p1` shape, and refuses a leading dash so an id can
 *  never be read as a flag. */
const ID = /^[A-Za-z0-9_][A-Za-z0-9_:.-]{0,63}$/

const fail = (error: string): Result => ({ ok: false, error })
const done = (o: Out): Result => (o.ok ? { ok: true, text: o.out } : { ok: false, error: o.error })

export function herdrHost(opts: HerdrOptions = {}): Host {
	const bin = opts.run ? null : findHerdr()
	const run: Runner = opts.run ?? (bin ? cliRunner(bin) : async () => ({ ok: false, error: 'herdr is not installed', missing: true }))
	const installed = opts.installed ?? (() => (opts.run ? true : findHerdr() !== null))
	const now = opts.now ?? Date.now
	const wait = opts.wait ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)))

	let current: Snapshot = emptySnapshot()
	let sizes = new Map<string, Size>()
	let paneWorkspace = new Map<string, string>()
	let focusedIn = new Map<string, string>()
	const mem: Memory = newMemory()
	const cache = new Map<string, { key: string; at: number; procs: HProcs }>()
	let started = -Infinity
	let inflight = false
	let absentUntil = -Infinity
	let installedAt = -Infinity
	let isInstalled = false

	const absent = () => {
		current = emptySnapshot()
		absentUntil = now() + ABSENT_MS
	}
	/** When a refresh last succeeded. */
	let goodAt = -Infinity
	/** A refresh that failed for a reason that may pass: the last snapshot stands, and the
	 *  next poll tries again — but not forever, or sessions closed meanwhile would be shown
	 *  as seated; after ABSENT_MS of nothing but failures it is dropped. */
	const stumble = () => {
		if (now() - goodAt >= ABSENT_MS) current = emptySnapshot()
	}

	async function refresh() {
		inflight = true
		try {
			// The binary lookup is a few stats; still cached, because absence is the common
			// case on a Mac with only cmux and this runs every two seconds.
			if (now() - installedAt >= ABSENT_MS) {
				isInstalled = installed()
				installedAt = now()
			}
			if (!isInstalled) return absent()
			const snap = result<{ snapshot?: HSession }>(await run(['api', 'snapshot']))
			// Only herdr gone or its server down is worth a minute's silence. Anything else — a
			// timeout under load, a reply that did not parse — is one bad poll: blanking on it
			// hid every herdr session for 60s. Keep the last snapshot and ask again next time.
			if (!snap.ok) return snap.missing || snap.code === 'server_not_running' ? absent() : stumble()
			const s = snap.result.snapshot ?? {}
			const t = now()
			goodAt = t
			const procs = new Map<string, HProcs | undefined>()
			const seen = new Set<string>()
			await Promise.all(
				(s.panes ?? []).map(async (p) => {
					seen.add(p.pane_id)
					// Only panes Claude is in or has been in. A plain shell is never borrowed (see
					// `Shell.hadClaude`), so its processes answer no question anyone asks, and each
					// ask is a process spawn — measured ~11 cpu-ms apiece from node at load ~20.
					if (!ID.test(p.pane_id) || !(claudeHint(p) || mem.claude.has(p.pane_id))) return
					// Asked again only when herdr's view of the pane changes (its agent comes or goes,
					// its status or title moves) or the answer is PROCS_MAX_AGE_MS old. That holds for
					// a pane Claude has left too: asking those every refresh made the cost grow with
					// every pane Claude ever ran in — a reviewer measured 8 CLI calls, 17.2 cpu-ms
					// parent-side per refresh, with 7 of them. Their `idle` may now lag, but nothing
					// types on it: `idleNow` asks afresh right before typing. With oh-my-zsh's title
					// hook a job starting moves the revision anyway (measured: `sleep 6` took a
					// scratch pane from revision 7 to 8 and back to 9 when it ended), and a placement
					// by tty is unaffected, since a pane keeps its tty.
					const key = `${p.revision}|${p.agent}`
					const hit = cache.get(p.pane_id)
					if (hit && hit.key === key && t - hit.at < PROCS_MAX_AGE_MS) return void procs.set(p.pane_id, hit.procs)
					const r = result<{ process_info?: HProcs }>(await run(['pane', 'process-info', '--pane', p.pane_id]))
					const got = r.ok ? r.result.process_info : undefined
					procs.set(p.pane_id, got)
					if (got) cache.set(p.pane_id, { key, at: t, procs: got })
					else cache.delete(p.pane_id)
				}),
			)
			for (const id of cache.keys()) if (!seen.has(id)) cache.delete(id)
			// Codex panes are seated by their title's thread name (model.ts codexTitleName).
			const built = buildSnapshot(s, procs, mem, (name) => threadIdByName(name))
			current = built.snapshot
			sizes = built.sizes
			paneWorkspace = new Map((s.panes ?? []).map((p) => [p.pane_id, p.workspace_id]))
			// For a ref that names only a workspace: the pane herdr itself has focused in that
			// workspace's active tab — herdr's own record, never "whatever is focused anywhere".
			const active = new Set((s.workspaces ?? []).map((w) => w.active_tab_id))
			focusedIn = new Map()
			for (const l of s.layouts ?? []) if (l.workspace_id && l.focused_pane_id && active.has(l.tab_id)) focusedIn.set(l.workspace_id, l.focused_pane_id)
		} catch {
			stumble()
		} finally {
			inflight = false
		}
	}

	/**
	 * The pane a ref names, checked before anything is read from or typed into it. A pane
	 * this host has seen must belong to the workspace the ref says; herdr itself answers
	 * `pane_not_found` for one that does not exist (measured) rather than falling back to the
	 * focused pane, which is the cmux trap this guards against regardless.
	 */
	function paneOf(ref: PaneRef, typing: boolean): string | { error: string } {
		if (ref.host !== 'herdr') return { error: 'not a herdr pane' }
		if (!ID.test(ref.workspace)) return { error: 'not a herdr workspace id' }
		const pane = ref.surface ?? (typing ? undefined : focusedIn.get(ref.workspace))
		if (!pane) return { error: typing ? 'which pane to type into was not given' : 'no pane known in that workspace' }
		if (!ID.test(pane)) return { error: 'not a herdr pane id' }
		const known = paneWorkspace.get(pane)
		if (known !== undefined ? known !== ref.workspace : pane.includes(':') && !pane.startsWith(`${ref.workspace}:`)) return { error: 'that pane is not in that workspace' }
		return pane
	}

	/** Waits for a new pane's shell to be up and own its terminal, with no job running. */
	async function shellReady(pane: string, deadline: number): Promise<boolean> {
		while (now() < deadline) {
			const r = result<{ process_info?: HProcs }>(await run(['pane', 'process-info', '--pane', pane]))
			if (r.ok && idleShell(r.result.process_info)) return true
			await wait(150)
		}
		return false
	}

	return {
		name: 'herdr',

		async reach() {
			if (!installed()) return { ok: false, why: 'herdr is not installed' }
			const r = result(await run(['api', 'snapshot']))
			return r.ok ? { ok: true } : { ok: false, why: r.missing ? 'herdr is not installed' : `herdr is not answering: ${r.error}` }
		},

		snapshot() {
			const t = now()
			if (!inflight && t >= absentUntil && t - started >= REFRESH_MS) {
				started = t
				void refresh()
			}
			return current
		},

		async grid(ref) {
			const pane = paneOf(ref, false)
			if (typeof pane !== 'string') return fail(pane.error)
			const r = await run(['pane', 'read', pane, '--source', 'visible', '--ansi'])
			if (!r.ok) return done(r)
			return { ok: true, text: JSON.stringify(ansiGrid(r.out, sizes.get(pane) ?? {})) }
		},

		async text(ref, lines) {
			const pane = paneOf(ref, false)
			if (typeof pane !== 'string') return fail(pane.error)
			const n = Math.max(1, Math.min(1000, Math.floor(lines) || 1))
			const r = await run(['pane', 'read', pane, '--source', 'visible', '--lines', String(n)])
			return r.ok ? { ok: true, text: r.out.replace(/\r\n/g, '\n') } : done(r)
		},

		async input(ref, text) {
			const pane = paneOf(ref, true)
			if (typeof pane !== 'string') return fail(pane.error)
			if (!text) return { ok: true, text: '' }
			// `pane send-text` takes the text as one literal argument: measured, `--help` and a
			// leading `-n` were typed as text rather than read as flags, so nothing is escaped.
			return done(await run(['pane', 'send-text', pane, text]))
		},

		async key(ref, key) {
			const pane = paneOf(ref, true)
			if (typeof pane !== 'string') return fail(pane.error)
			const name = KEYS[String(key).toLowerCase() as KeyName]
			if (!name) return fail(`not an answerable key: ${String(key).slice(0, 20)}`)
			return done(await run(['pane', 'send-keys', pane, name]))
		},

		async idleNow(ref) {
			const pane = paneOf(ref, true)
			if (typeof pane !== 'string') return false
			// One process spawn, asked now: the snapshot's `idle` is from the last refresh.
			const r = result<{ process_info?: HProcs }>(await run(['pane', 'process-info', '--pane', pane]))
			return r.ok && idleShell(r.result.process_info)
		},

		async spawn(dir, title, command) {
			if (!dir || /[\0\r\n]/.test(dir)) return fail('not a directory')
			// One line: a newline would run whatever follows it as a second command.
			if (!command.trim() || /[\0\r\n]/.test(command)) return fail('not a single command')
			const label = title.replace(/[^\w .-]/g, '').slice(0, 40) || 'new session'
			const made = result<{ workspace?: { workspace_id?: string }; root_pane?: { pane_id?: string } }>(
				await run(['workspace', 'create', '--cwd', dir, '--label', label, '--no-focus']),
			)
			if (!made.ok) return fail(made.error)
			const workspace = made.result.workspace?.workspace_id
			const pane = made.result.root_pane?.pane_id
			if (!workspace || !pane || !ID.test(workspace) || !ID.test(pane)) return fail('herdr did not say which workspace it made')
			const at: PaneRef = { host: 'herdr', workspace, surface: pane }
			// herdr has no way to start a pane on a command — `workspace create` and
			// `pane split` take none on the CLI (the socket's layout.apply does, and the CLI is
			// the only transport used here) — so the command is typed into the new shell.
			//
			// Typed blind, it was measured to lose its first character: oh-my-zsh's update
			// question (`read -k 1`) took the `c` of `claude` and the shell ran `laude`. Hence
			// two steps. Wait until the shell is running and owns the terminal (`idleShell`),
			// then send ctrl+u alone:
			// at a prompt it clears an empty line, and at that question it is the answer —
			// anything but y/Y/Enter means "not now" — so the command lands at a real prompt.
			// Measured on scratch panes: without the ctrl+u, `cho: command not found`; with
			// it, sent at the question or typed ahead before it, the command ran whole.
			if (!(await shellReady(pane, now() + 15_000))) return { ok: false, error: 'the new pane never came to a shell prompt', pane: at }
			const cleared = await run(['pane', 'send-keys', pane, 'ctrl+u'])
			if (!cleared.ok) return { ok: false, error: cleared.error, pane: at }
			// `pane run` sends the text and Enter as one submission, honoring bracketed paste.
			const ran = await run(['pane', 'run', pane, command])
			if (!ran.ok) return { ok: false, error: ran.error, pane: at }
			return { ok: true, text: workspace, pane: at }
		},

		async jump(position) {
			// Asked fresh rather than taken from the last snapshot: a number key is pressed
			// rarely, and a workspace closed since then would renumber the ones after it.
			const list = result<{ workspaces?: HWorkspace[] }>(await run(['workspace', 'list']))
			if (!list.ok) return fail(list.error)
			const ws = (list.result.workspaces ?? []).find((w) => w.number === position)?.workspace_id
			if (!ws || !ID.test(ws)) return fail(`no herdr workspace ${position}`)
			return done(await run(['workspace', 'focus', ws]))
		},

		async focus(ref) {
			const pane = ref.surface
			if (!ID.test(ref.workspace) || (pane !== undefined && !ID.test(pane))) return fail('not a herdr pane')
			const ws = await run(['workspace', 'focus', ref.workspace])
			if (!ws.ok || !pane) return done(ws)
			// The workspace alone shows whichever of its tabs was last up; a session in a
			// second tab needs that tab too. herdr's CLI focuses a tab but not a pane
			// (measured on the PC, herdr 0.9.x), so a pane split beside another is
			// in view but may not hold the cursor.
			const got = result<{ pane?: { tab_id?: string }; tab_id?: string }>(await run(['pane', 'get', pane]))
			const tab = got.ok ? (got.result.pane?.tab_id ?? got.result.tab_id) : undefined
			if (!tab || !ID.test(tab)) return done(ws)
			return done(await run(['tab', 'focus', tab]))
		},
	}
}
