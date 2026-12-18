/**
 * The herdr host against a stand-in CLI. Replies are shaped like herdr 0.9.5's real ones,
 * captured on this Mac (pane ids, process-info with an MCP server sharing claude's group,
 * a fresh shell running oh-my-zsh's `curl`), so these test the replies herdr really sends.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import { findHerdr, failure, result } from './cli.ts'
import { ABSENT_MS, PROCS_MAX_AGE_MS, REFRESH_MS, herdrHost } from './index.ts'
import { type HProcs, type HSession, buildSnapshot, claudeHint, codexTitleName, idleShell, newMemory } from './model.ts'

const CLAUDE_PID = 48860
const session = (over: Partial<HSession> = {}): HSession => ({
	workspaces: [
		{ workspace_id: 'w1', number: 1, label: 'proj', agent_status: 'idle', active_tab_id: 'w1:t1' },
		{ workspace_id: 'w2', number: 2, label: 'other', agent_status: 'done', active_tab_id: 'w2:t2' },
	],
	panes: [
		{ pane_id: 'w1:p1', workspace_id: 'w1', tab_id: 'w1:t1', revision: 5, cwd: '/p', foreground_cwd: '/p', agent: 'claude', agent_status: 'idle', terminal_title_stripped: 'Claude Code', scroll: { viewport_rows: 40 } },
		{ pane_id: 'w1:p2', workspace_id: 'w1', tab_id: 'w1:t1', revision: 3, cwd: '/p/sub', terminal_title_stripped: 'zsh', scroll: { viewport_rows: 38 } },
		{ pane_id: 'w2:p3', workspace_id: 'w2', tab_id: 'w2:t2', revision: 2, cwd: '/q', terminal_title_stripped: 'zsh' },
	],
	layouts: [
		{ tab_id: 'w1:t1', workspace_id: 'w1', focused_pane_id: 'w1:p1', panes: [{ pane_id: 'w1:p1', rect: { width: 60, height: 40 } }, { pane_id: 'w1:p2', rect: { width: 60, height: 40 } }] },
		{ tab_id: 'w2:t2', workspace_id: 'w2', focused_pane_id: 'w2:p3', panes: [{ pane_id: 'w2:p3', rect: { width: 120, height: 40 } }] },
	],
	...over,
})
const procs: Record<string, HProcs> = {
	'w1:p1': {
		shell_pid: 47535,
		foreground_process_group_id: CLAUDE_PID,
		foreground_processes: [
			{ pid: 4242, argv0: 'codebase-memory-mcp', name: 'codebase-memory' },
			{ pid: CLAUDE_PID, argv0: 'claude', argv: ['claude', '--session-id', 'x'], name: '2.1.345' },
		],
	},
	'w1:p2': { shell_pid: 700, foreground_process_group_id: 700, foreground_processes: [{ pid: 700, argv0: 'zsh' }] },
	'w2:p3': { shell_pid: 800, foreground_process_group_id: 800, foreground_processes: [{ pid: 1234, argv0: 'curl' }, { pid: 800, argv0: 'zsh' }] },
}

/** A stand-in herdr: answers from `replies`, records every call. */
function fake(replies: (args: string[]) => { ok: true; out: string } | { ok: false; error: string; code?: string; missing?: boolean } | undefined = () => undefined) {
	const calls: string[][] = []
	let snap = session()
	const run = async (args: string[]) => {
		calls.push(args)
		const own = replies(args)
		if (own) return own
		const [a, b] = args
		if (a === 'api' && b === 'snapshot') return { ok: true as const, out: JSON.stringify({ id: 'cli:api:snapshot', result: { snapshot: snap, type: 'session_snapshot' } }) }
		if (a === 'pane' && b === 'process-info') return { ok: true as const, out: JSON.stringify({ result: { process_info: { pane_id: args[3], ...procs[args[3]] } } }) }
		if (a === 'pane' && (b === 'send-text' || b === 'send-keys' || b === 'run')) return { ok: true as const, out: JSON.stringify({ result: { type: 'ok' } }) }
		if (a === 'workspace' && b === 'list') return { ok: true as const, out: JSON.stringify({ result: { workspaces: snap.workspaces } }) }
		if (a === 'workspace' && b === 'focus') return { ok: true as const, out: JSON.stringify({ result: { type: 'ok' } }) }
		return { ok: false as const, error: `unexpected ${args.join(' ')}` }
	}
	return { run, calls, set: (s: HSession) => (snap = s) }
}

/** Lets a background refresh (one snapshot + N process-info) finish. */
const settle = () => new Promise((r) => setTimeout(r, 5))

function host(f = fake(), clock = { t: 1_000_000 }, installed = () => true) {
	return { h: herdrHost({ run: f.run, installed, now: () => clock.t, wait: async () => void (clock.t += 150) }), f, clock }
}

// --- the snapshot --------------------------------------------------------------------------

test('a Claude Code pane is placed by its process id, the way the session registry names it', () => {
	const { snapshot } = buildSnapshot(session(), new Map(Object.entries(procs)), newMemory())
	const seat = snapshot.byPid.get(CLAUDE_PID)
	assert.ok(seat)
	assert.equal(seat.host, 'herdr')
	assert.equal(seat.workspace, 'w1')
	assert.equal(seat.surface, 'w1:p1')
	assert.equal(seat.tab, 1, "the workspace's number, as herdr shows it")
	assert.deepEqual(
		seat.panes.map((p) => [p.surface, p.dir]),
		[
			['w1:p1', '/p'],
			['w1:p2', '/p/sub'],
		],
		'the panes of its own tab, with where each shell is',
	)
	assert.equal(snapshot.byPid.has(47535), false, 'the shell is not the session')
})

test('a reported session id seats the session directly, and is remembered after it exits', () => {
	const mem = newMemory()
	const sid = 'ee8affa6-c228-4995-90ac-108c53bc7666'
	const live = session()
	live.panes![0].agent_session = { agent: 'claude', kind: 'id', value: sid, source: 'hook' } as never
	const now = buildSnapshot(live, new Map(), mem).snapshot.seats.get(sid)
	assert.equal(now?.surface, 'w1:p1')
	assert.equal(now?.live, true, 'attached now, so it beats a seat another host only remembers')
	// the agent exits: herdr drops agent and agent_session, the pane stays
	const after = session()
	delete after.panes![0].agent
	const { snapshot } = buildSnapshot(after, new Map(), mem)
	assert.equal(snapshot.seats.get(sid)?.surface, 'w1:p1', 'the closed session can still be resumed where it was')
	assert.equal(snapshot.seats.get(sid)?.live, undefined, 'but only remembered')
	const shell = snapshot.shells.find((s) => s.at.surface === 'w1:p1')
	assert.equal(shell?.lastSession, sid)
	assert.equal(shell?.hadClaude, true, 'remembered, though herdr no longer says claude')
})

test('memory of a pane is dropped once the pane is gone', () => {
	const mem = newMemory()
	buildSnapshot(session(), new Map(), mem)
	assert.ok(mem.claude.has('w1:p1'))
	buildSnapshot(session({ panes: [] }), new Map(), mem)
	assert.equal(mem.claude.size, 0)
})

test('idle means the shell owns the foreground group; its prompt helpers are not a job', () => {
	assert.equal(idleShell(procs['w1:p2']), true)
	assert.equal(idleShell(procs['w1:p1']), false, 'claude in the foreground')
	// measured at a prompt: git, node, printf, tail beside zsh in 6 of 8 samples
	assert.equal(idleShell(procs['w2:p3']), true, "oh-my-zsh's curl runs in the shell's own group")
	assert.equal(idleShell(undefined), false, 'unknown is not idle')
	assert.equal(idleShell({ shell_pid: 5, foreground_processes: [] }), true)
	// no group reported: only the shell alone counts
	assert.equal(idleShell({ shell_pid: 5, foreground_processes: [{ pid: 5 }] }), true)
	assert.equal(idleShell({ shell_pid: 5, foreground_processes: [{ pid: 6 }, { pid: 5 }] }), false)
})

test('shells carry dir, idle and whether Claude ran there; a plain shell is never marked', () => {
	const { snapshot } = buildSnapshot(session(), new Map(Object.entries(procs)), newMemory())
	const by = new Map(snapshot.shells.map((s) => [s.at.surface, s]))
	assert.deepEqual([by.get('w1:p1')?.idle, by.get('w1:p1')?.hadClaude], [false, true])
	assert.deepEqual([by.get('w1:p2')?.idle, by.get('w1:p2')?.hadClaude, by.get('w1:p2')?.dir], [true, false, '/p/sub'])
	assert.equal(by.get('w2:p3')?.hadClaude, false)
})

test('unread is herdr saying done; a tty, when herdr gives one, places a pane too', () => {
	const withTty = { ...procs, 'w2:p3': { ...procs['w2:p3'], tty: '/dev/ttys9' } }
	const { snapshot } = buildSnapshot(session(), new Map(Object.entries(withTty)), newMemory())
	assert.equal(snapshot.byTty.get('ttys9')?.surface, 'w2:p3')
	assert.equal(snapshot.byTty.get('/dev/ttys9')?.unread, true)
	assert.equal(snapshot.byPid.get(CLAUDE_PID)?.unread, false)
})

test('the size a screen is drawn at: herdr rows, the rect minus its border as a floor for columns', () => {
	const { sizes } = buildSnapshot(session(), new Map(), newMemory())
	// measured: a split 60-wide rect was 57 columns, an unsplit 120-wide one 119
	assert.deepEqual(sizes.get('w1:p2'), { rows: 38, columns: 57 })
	assert.deepEqual(sizes.get('w2:p3'), { columns: 119 })
})

// --- refreshing ----------------------------------------------------------------------------

test('snapshot() never waits: empty at first, filled by a background refresh', async () => {
	const { h, f } = host()
	assert.equal(h.snapshot().byPid.size, 0)
	await settle()
	assert.equal(h.snapshot().byPid.get(CLAUDE_PID)?.surface, 'w1:p1')
	// one snapshot, and processes only for the pane Claude is in: plain shells are not asked
	assert.deepEqual(
		f.calls.map((c) => c.join(' ')),
		['api snapshot', 'pane process-info --pane w1:p1'],
	)
})

test("a running Claude's processes are asked again only when herdr's view of its pane moves", async () => {
	const f = fake()
	const { h, clock } = host(f)
	const tick = async () => {
		clock.t += REFRESH_MS
		h.snapshot()
		await settle()
		return f.calls.filter((c) => c[1] === 'process-info').length
	}
	assert.equal(await tick(), 1)
	assert.equal(await tick(), 1, 'same revision, same agent: the cached pid stands')
	const moved = session()
	moved.panes![0].revision = 6
	f.set(moved)
	assert.equal(await tick(), 2, 'a new revision is asked about')
	clock.t += PROCS_MAX_AGE_MS
	assert.equal(await tick(), 3, 'and never older than the cap, whatever the revision says')
	assert.equal(h.snapshot().byPid.get(CLAUDE_PID)?.surface, 'w1:p1', 'a cached answer still places the session')
})

test("a shell whose title merely contains a path with 'claude' in it is not Claude's", () => {
	// measured: every scratch pane here was titled `user@host:/private/tmp/claude-501/…`
	const pane = { pane_id: 'w1:p9', workspace_id: 'w1', tab_id: 'w1:t1', terminal_title_stripped: 'me@mac:/private/tmp/claude-501/s/x' }
	assert.equal(claudeHint(pane), false)
	assert.equal(claudeHint({ ...pane, terminal_title_stripped: 'Claude Code' }), true)
	assert.equal(claudeHint({ ...pane, agent: 'claude' }), true)
})

test("a pane Claude has left is cached like a running one, so panes Claude once used cost nothing extra", async () => {
	// Asked every refresh, this was 8 CLI calls and 17.2 cpu-ms per refresh with 7 such panes.
	const f = fake()
	const { h, clock } = host(f)
	const tick = async () => {
		clock.t += REFRESH_MS
		h.snapshot()
		await settle()
	}
	await tick()
	const gone = session()
	delete gone.panes![0].agent
	gone.panes![0].terminal_title_stripped = 'zsh'
	f.set(gone)
	const asked = () => f.calls.filter((c) => c.join(' ') === 'pane process-info --pane w1:p1').length
	for (let i = 0; i < 3; i++) await tick()
	assert.equal(asked(), 2, 'once while Claude ran, once when its agent left, then not while nothing moved')
	const shell = () => h.snapshot().shells.find((s) => s.at.surface === 'w1:p1')
	assert.equal(shell()?.hadClaude, true)
	assert.equal(shell()?.idle, false, "the cached answer is used (the fake's procs still show claude)")
	assert.equal(h.snapshot().byPid.get(CLAUDE_PID)?.surface, 'w1:p1', 'placement still comes from the cached answer')
	const moved = session()
	delete moved.panes![0].agent
	moved.panes![0].revision = 9
	f.set(moved)
	await tick()
	assert.equal(asked(), 3, 'a new revision (a job starting moves the title) is asked about')
	clock.t += PROCS_MAX_AGE_MS
	await tick()
	assert.equal(asked(), 4, 'and never older than the cap')
	assert.equal(f.calls.some((c) => c[3] === 'w1:p2' || c[3] === 'w2:p3'), false, 'plain shells never')
})

test('refreshes at most every two seconds, and only when asked', async () => {
	const { h, f, clock } = host()
	h.snapshot()
	await settle()
	const after = f.calls.length
	for (let i = 0; i < 5; i++) h.snapshot()
	await settle()
	assert.equal(f.calls.length, after, 'asked five times within the interval, refreshed once')
	clock.t += REFRESH_MS
	await settle()
	assert.equal(f.calls.length, after, 'time passing alone refreshes nothing')
	h.snapshot()
	await settle()
	assert.equal(f.calls[after].join(' '), 'api snapshot')
})

test('herdr not installed: empty, silent, and not asked again for a minute', async () => {
	const f = fake()
	let looked = 0
	const { h, clock } = host(f, undefined, () => (looked++, false))
	h.snapshot()
	await settle()
	assert.equal(f.calls.length, 0, 'no process spawned for an absent binary')
	clock.t += REFRESH_MS * 5
	h.snapshot()
	await settle()
	assert.equal(looked, 1)
	clock.t += ABSENT_MS
	h.snapshot()
	await settle()
	assert.equal(looked, 2)
	assert.deepEqual(await h.reach(), { ok: false, why: 'herdr is not installed' })
})

test('server not running: empty, and the next try is a minute away', async () => {
	let down = true
	const f = fake((a) => (down && a[0] === 'api' ? { ok: false, error: 'no herdr server is running', code: 'server_not_running' } : undefined))
	const { h, clock } = host(f)
	h.snapshot()
	await settle()
	assert.equal(h.snapshot().shells.length, 0)
	down = false
	clock.t += REFRESH_MS
	h.snapshot()
	await settle()
	assert.equal(f.calls.length, 1, 'not retried every poll')
	clock.t += ABSENT_MS
	h.snapshot()
	await settle()
	assert.equal(h.snapshot().shells.length, 3)
	const r = await herdrHost({ run: async () => ({ ok: false, error: 'no herdr server is running' }), installed: () => true }).reach()
	assert.equal(r.ok, false)
	assert.match(r.why ?? '', /not answering: no herdr server/)
})

// --- reading and typing --------------------------------------------------------------------

test('grid reads the visible screen with colors and converts it to render_grid', async () => {
	const f = fake((a) => (a[1] === 'read' ? { ok: true, out: '\x1b[0m\x1b[38;5;1mhi\x1b[0m\r\n> ' } : undefined))
	const { h } = host(f)
	h.snapshot()
	await settle()
	const r = await h.grid({ host: 'herdr', workspace: 'w1', surface: 'w1:p2' })
	assert.ok(r.ok)
	assert.deepEqual(f.calls.at(-1), ['pane', 'read', 'w1:p2', '--source', 'visible', '--ansi'])
	const g = JSON.parse(r.text).render_grid
	assert.equal(g.rows, 38)
	assert.equal(g.columns, 57)
	assert.equal(g.row_spans[0].text, 'hi')
	assert.equal(g.styles.find((s: { id: number }) => s.id === g.row_spans[0].style_id).foreground, '#cd0000')
})

test("a workspace-only ref reads the pane herdr has focused in THAT workspace, and never types", async () => {
	const f = fake((a) => (a[1] === 'read' ? { ok: true, out: 'x' } : undefined))
	const { h } = host(f)
	h.snapshot()
	await settle()
	assert.ok((await h.text({ host: 'herdr', workspace: 'w2' }, 5)).ok)
	assert.deepEqual(f.calls.at(-1), ['pane', 'read', 'w2:p3', '--source', 'visible', '--lines', '5'])
	const typed = await h.input({ host: 'herdr', workspace: 'w2' }, 'hello')
	assert.equal(typed.ok, false)
	assert.equal(f.calls.at(-1)?.[1], 'read', 'nothing typed')
})

test('a pane that is not in the named workspace is refused before anything is sent', async () => {
	const { h, f } = host()
	h.snapshot()
	await settle()
	const n = f.calls.length
	for (const ref of [
		{ host: 'herdr' as const, workspace: 'w2', surface: 'w1:p1' },
		{ host: 'herdr' as const, workspace: 'w9', surface: 'w1:p7' },
		{ host: 'herdr' as const, workspace: 'w1', surface: '--help' },
		{ host: 'herdr' as const, workspace: '-w1', surface: 'w1:p1' },
		{ host: 'cmux' as const, workspace: 'w1', surface: 'w1:p1' },
	]) {
		assert.equal((await h.input(ref, 'x')).ok, false, JSON.stringify(ref))
		assert.equal((await h.key(ref, 'enter')).ok, false)
		assert.equal((await h.grid(ref)).ok, false)
	}
	assert.equal(f.calls.length, n, 'no call reached herdr')
})

test('input is literal text, one argument, no Enter', async () => {
	const { h, f } = host()
	const ref = { host: 'herdr' as const, workspace: 'w1', surface: 'w1:p1' }
	assert.ok((await h.input(ref, '-n hello --help')).ok)
	assert.deepEqual(f.calls.at(-1), ['pane', 'send-text', 'w1:p1', '-n hello --help'])
})

test('every key the server accepts maps to a herdr key name, and nothing else does', async () => {
	const { h, f } = host()
	const ref = { host: 'herdr' as const, workspace: 'w1', surface: 'w1:p1' }
	const want: Record<string, string> = { up: 'up', down: 'down', enter: 'enter', escape: 'esc', 'ctrl+enter': 'ctrl+enter', 'shift+tab': 'shift+tab', 'ctrl+b': 'ctrl+b', 'ctrl+o': 'ctrl+o', 'ctrl+u': 'ctrl+u', tab: 'tab' }
	for (const [ours, theirs] of Object.entries(want)) {
		assert.ok((await h.key(ref, ours as never)).ok, ours)
		assert.deepEqual(f.calls.at(-1), ['pane', 'send-keys', 'w1:p1', theirs])
	}
	const n = f.calls.length
	assert.equal((await h.key(ref, 'ctrl+c' as never)).ok, false)
	assert.equal((await h.key(ref, 'y' as never)).ok, false)
	assert.equal(f.calls.length, n)
})

test('idleNow asks herdr now, not the last refresh', async () => {
	const { h, f } = host()
	h.snapshot()
	await settle()
	const n = f.calls.length
	assert.equal(await h.idleNow({ host: 'herdr', workspace: 'w1', surface: 'w1:p2' }), true)
	assert.deepEqual(f.calls.at(-1), ['pane', 'process-info', '--pane', 'w1:p2'])
	assert.equal(await h.idleNow({ host: 'herdr', workspace: 'w1', surface: 'w1:p1' }), false, 'claude in the foreground')
	assert.equal(f.calls.length, n + 2, 'one process-info per question')
	assert.equal(await h.idleNow({ host: 'herdr', workspace: 'w2', surface: 'w1:p2' }), false, 'a pane in another workspace')
	assert.equal(await h.idleNow({ host: 'herdr', workspace: 'w1' }), false, 'no pane named')
	assert.equal(f.calls.length, n + 2, 'and neither of those reached herdr')
})

test('one failed snapshot (a timeout, a bad reply) keeps the last one and retries on the next poll', async () => {
	let fail: { ok: false; error: string } | { ok: true; out: string } | undefined
	const f = fake((a) => (a[0] === 'api' ? fail : undefined))
	const { h, clock } = host(f)
	const tick = async () => {
		clock.t += REFRESH_MS
		h.snapshot()
		await settle()
	}
	await tick()
	assert.equal(h.snapshot().shells.length, 3)
	const tries = () => f.calls.filter((c) => c[0] === 'api').length
	for (const bad of [{ ok: false as const, error: 'spawnSync herdr ETIMEDOUT' }, { ok: true as const, out: 'not json' }]) {
		fail = bad
		await tick()
		assert.equal(h.snapshot().shells.length, 3, `still shown after: ${JSON.stringify(bad)}`)
	}
	fail = undefined
	const before = tries()
	await tick()
	assert.equal(tries(), before + 1, 'asked again two seconds later, not a minute')
	// Failing for a whole minute is not one bad poll: what was shown is dropped.
	fail = { ok: false, error: 'timed out' }
	for (let i = 0; i <= ABSENT_MS / REFRESH_MS; i++) await tick()
	assert.equal(h.snapshot().shells.length, 0)
})

// --- opening a tab -------------------------------------------------------------------------

test('spawn makes a workspace, waits for its shell, clears the line, then runs the command', async () => {
	let shellBusy = 2
	const f = fake((a) => {
		if (a[0] === 'workspace' && a[1] === 'create')
			return { ok: true, out: JSON.stringify({ result: { workspace: { workspace_id: 'w9' }, root_pane: { pane_id: 'w9:p1' }, tab: { tab_id: 'w9:t1' } } }) }
		if (a[1] === 'process-info' && a[3] === 'w9:p1')
			return {
				ok: true,
				out: JSON.stringify({ result: { process_info: shellBusy-- > 0 ? procs['w1:p1'] : procs['w1:p2'] } }),
			}
		return undefined
	})
	const { h } = host(f)
	const r = await h.spawn('/p', 'my proj!', 'claude --session-id 123')
	assert.ok(r.ok, JSON.stringify(r))
	assert.equal(r.text, 'w9')
	assert.deepEqual(r.pane, { host: 'herdr', workspace: 'w9', surface: 'w9:p1' })
	const seq = f.calls.map((c) => c.join(' '))
	assert.deepEqual(seq[0], 'workspace create --cwd /p --label my proj --no-focus')
	assert.deepEqual(seq.slice(1), [
		'pane process-info --pane w9:p1',
		'pane process-info --pane w9:p1',
		'pane process-info --pane w9:p1',
		'pane send-keys w9:p1 ctrl+u',
		'pane run w9:p1 claude --session-id 123',
	])
})

test('spawn types nothing into a pane whose shell never comes to a prompt', async () => {
	const f = fake((a) => {
		if (a[1] === 'create') return { ok: true, out: JSON.stringify({ result: { workspace: { workspace_id: 'w9' }, root_pane: { pane_id: 'w9:p1' } } }) }
		if (a[1] === 'process-info') return { ok: true, out: JSON.stringify({ result: { process_info: procs['w1:p1'] } }) }
		return undefined
	})
	const { h } = host(f)
	const r = await h.spawn('/p', 't', 'claude')
	assert.equal(r.ok, false)
	assert.equal(r.pane?.surface, 'w9:p1', 'the pane is still named, so the caller can show it')
	assert.ok(!f.calls.some((c) => c[1] === 'run' || c[1] === 'send-keys' || c[1] === 'send-text'))
})

test('spawn refuses a command that is two commands', async () => {
	const { h, f } = host()
	assert.equal((await h.spawn('/p', 't', 'claude\nrm -rf ~')).ok, false)
	assert.equal((await h.spawn('/p\n', 't', 'claude')).ok, false)
	assert.equal(f.calls.length, 0)
})

test('jump focuses the workspace with that number, asked fresh', async () => {
	const { h, f } = host()
	assert.ok((await h.jump!(2)).ok)
	assert.deepEqual(f.calls.at(-1), ['workspace', 'focus', 'w2'])
	assert.equal((await h.jump!(7)).ok, false)
	assert.equal(h.click, undefined, 'herdr has no mouse input')
	assert.equal(h.fit, undefined)
	assert.equal(h.reveal, undefined)
})

test("focus brings the pane's workspace and then its own tab forward", async () => {
	const f = fake((a) => (a[0] === 'pane' && a[1] === 'get' ? { ok: true, out: JSON.stringify({ result: { pane: { pane_id: 'w2:p3', tab_id: 'w2:t4' } } }) } : a[0] === 'tab' && a[1] === 'focus' ? { ok: true, out: JSON.stringify({ result: { type: 'ok' } }) } : undefined))
	const { h } = host(f)
	assert.ok((await h.focus!({ host: 'herdr', workspace: 'w2', surface: 'w2:p3' })).ok)
	assert.deepEqual(f.calls.slice(-3), [['workspace', 'focus', 'w2'], ['pane', 'get', 'w2:p3'], ['tab', 'focus', 'w2:t4']])
})

test('focus refuses an id herdr would not take, before running anything', async () => {
	const { h, f } = host()
	assert.equal((await h.focus!({ host: 'herdr', workspace: 'w2; rm', surface: 'w2:p1' })).ok, false)
	assert.equal((await h.focus!({ host: 'herdr', workspace: 'w2', surface: '--all' })).ok, false)
	assert.equal(f.calls.length, 0)
})

// --- the CLI -------------------------------------------------------------------------------

test('finding herdr: the override, then PATH, then where its installer puts it', () => {
	const has = (set: string[]) => (f: string) => set.includes(f)
	assert.equal(findHerdr({ GUILDHALL_HERDR: '/x/herdr' }, 'darwin', has([])), '/x/herdr')
	assert.equal(findHerdr({ PATH: '/a:/b' }, 'darwin', has(['/b/herdr', '/h/.local/bin/herdr']), '/h'), '/b/herdr')
	assert.equal(findHerdr({ PATH: '/a' }, 'linux', has(['/h/.local/bin/herdr']), '/h'), '/h/.local/bin/herdr')
	assert.equal(findHerdr({ PATH: '/a' }, 'darwin', has([]), '/h'), null)
	// Where herdr's install.ps1 puts it when PATH does not have it yet (a service started
	// before the user's PATH was updated): the current release, then the compatibility alias.
	assert.equal(findHerdr({ PATH: 'C:\\bin' }, 'win32', has(['C:\\U\\.herdr\\packages\\standalone\\current\\herdr.exe']), 'C:\\U'), 'C:\\U\\.herdr\\packages\\standalone\\current\\herdr.exe')
	assert.equal(findHerdr({ PATH: 'C:\\bin', LOCALAPPDATA: 'C:\\L' }, 'win32', has(['C:\\L\\Programs\\Herdr\\bin\\herdr.exe']), 'C:\\U'), 'C:\\L\\Programs\\Herdr\\bin\\herdr.exe')
	// The separate Herdr app's binary is not this herdr and is never picked up.
	assert.equal(findHerdr({ PATH: 'C:\\bin', LOCALAPPDATA: 'C:\\L' }, 'win32', has(['C:\\L\\Programs\\herdr-core\\herdr-core.exe']), 'C:\\U'), null)
	assert.equal(findHerdr({ PATH: 'C:\\bin' }, 'win32', has(['C:\\bin\\herdr.exe'])), 'C:\\bin\\herdr.exe')
})

test("herdr's JSON errors become its own words", () => {
	// verbatim from `herdr pane send-text w99:p1 x`
	const e = failure('', '{"error":{"code":"pane_not_found","message":"pane w99:p1 not found"},"id":"cli:request"}', 'exit 1')
	assert.deepEqual(e, { error: 'pane w99:p1 not found', code: 'pane_not_found' })
	assert.equal(failure('', 'plain words', 'x').error, 'plain words')
	assert.equal(result({ ok: true, out: 'not json' }).ok, false)
	assert.deepEqual(result({ ok: true, out: '{"id":"a","result":{"x":1}}' }), { ok: true, result: { x: 1 } })
})

test("a Qwen Code session is seated by the id herdr's Qwen integration reports, with herdr's verdict when it has one", () => {
	const qid = 'fb27e76f-0000-4000-8000-00000000000a'
	const s = session()
	s.panes![2].agent_session = { agent: 'qwen', kind: 'id', value: qid } as never
	s.panes![2].agent_status = 'blocked'
	const seat = buildSnapshot(s, new Map(), newMemory()).snapshot.seats.get(qid)
	assert.equal(seat?.surface, 'w2:p3')
	assert.equal(seat?.live, true)
	assert.equal(seat?.status, 'blocked')
	s.panes![2].agent_status = 'unknown'
	assert.equal(buildSnapshot(s, new Map(), newMemory()).snapshot.seats.get(qid)?.status, undefined, 'unknown is not a verdict')
})

test('a Qwen Code session is never remembered, so its id can never be resumed with claude', () => {
	const qid = 'fb27e76f-0000-4000-8000-00000000000b'
	const mem = newMemory()
	const s = session()
	s.panes![2].agent_session = { agent: 'qwen', kind: 'id', value: qid } as never
	buildSnapshot(s, new Map(), mem)
	const after = buildSnapshot(session(), new Map(), mem).snapshot
	assert.equal(after.seats.get(qid), undefined, 'gone when herdr stops reporting it')
	const shell = after.shells.find((x) => x.at.surface === 'w2:p3')
	assert.equal(shell?.lastSession, undefined)
	assert.equal(shell?.hadClaude, false, 'a pane Qwen ran in is not a pane Claude ran in')
})

test('a Claude conversation that last ran in a pane keeps its remembered seat while Qwen Code runs there', () => {
	const cid = 'ee8affa6-0000-4000-8000-00000000000c'
	const qid = 'fb27e76f-0000-4000-8000-00000000000d'
	const mem = newMemory()
	const first = session()
	first.panes![0].agent_session = { agent: 'claude', kind: 'id', value: cid } as never
	buildSnapshot(first, new Map(), mem)
	const then = session()
	delete then.panes![0].agent
	then.panes![0].agent_session = { agent: 'qwen', kind: 'id', value: qid } as never
	const snap = buildSnapshot(then, new Map(), mem).snapshot
	assert.equal(snap.seats.get(qid)?.surface, 'w1:p1')
	assert.equal(snap.seats.get(cid)?.surface, 'w1:p1', 'remembered, as before Qwen was read')
	assert.equal(snap.seats.get(cid)?.live, undefined)
})

test('a Codex pane is seated by the thread its title names, and only when one thread has that name', () => {
	const codexPane = { pane_id: 'w2:p3', workspace_id: 'w2', tab_id: 'w2:t2', revision: 2, cwd: '/q', agent: 'codex', agent_status: 'idle', terminal_title_stripped: 'Enable background gameplay | TEST-ONLY-user' }
	const s = session({ panes: [session().panes![0]!, session().panes![1]!, codexPane] })
	const byName = (n: string) => (n === 'Enable background gameplay' ? 'TEST-ONLY-thread' : undefined)
	const seat = buildSnapshot(s, new Map(), newMemory(), byName).snapshot.seats.get('TEST-ONLY-thread')
	assert.equal(seat?.surface, 'w2:p3')
	assert.equal(seat?.live, true)
	// No such thread, or no lookup at all: nothing is seated.
	assert.equal(buildSnapshot(s, new Map(), newMemory(), () => undefined).snapshot.seats.size, 0)
	assert.equal(buildSnapshot(s, new Map(), newMemory()).snapshot.seats.size, 0)
	assert.equal(codexTitleName({ ...codexPane, agent: 'claude' } as never), undefined, 'only a pane herdr marks as Codex')
})
