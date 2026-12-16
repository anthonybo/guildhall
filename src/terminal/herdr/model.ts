/**
 * herdr's view of its panes, turned into a `Snapshot`. Pure: the replies go in, the snapshot
 * comes out, so every rule here is tested without herdr.
 *
 * Shapes are herdr 0.9.5's, read from `herdr api schema --json` and from live replies on
 * this Mac. Only the fields used are typed; anything may be missing, and is treated as
 * not known rather than as false.
 */
import type { PaneInfo, Seat, Shell, Snapshot } from '../host.ts'

export type HPane = {
	pane_id: string
	workspace_id: string
	tab_id: string
	/** Bumped when herdr's view of the pane changes: its agent, status, title. NOT when a job
	 *  starts in a shell that sets no title — measured under `zsh -f`, `sleep 3` left it at 8. */
	revision?: number
	cwd?: string | null
	foreground_cwd?: string | null
	label?: string | null
	agent?: string | null
	agent_status?: string
	/** Set when an agent integration reported its session; absent on a plain install. */
	agent_session?: { agent?: string; kind?: string; value?: string } | null
	terminal_title_stripped?: string | null
	scroll?: { viewport_rows?: number } | null
}
export type HWorkspace = { workspace_id: string; number?: number; label?: string; agent_status?: string; active_tab_id?: string }
export type HLayout = { tab_id: string; workspace_id?: string; focused_pane_id?: string; panes?: { pane_id: string; rect?: { width?: number; height?: number } }[] }
/** `herdr api snapshot`'s `result.snapshot`. One call carries every workspace, tab, pane and
 *  layout — but no processes, hence `HProcs`. */
export type HSession = { panes?: HPane[]; workspaces?: HWorkspace[]; layouts?: HLayout[] }
/** `herdr pane process-info --pane P`'s `result.process_info`. */
export type HProcs = {
	shell_pid?: number | null
	foreground_process_group_id?: number | null
	foreground_processes?: { pid: number; argv0?: string; argv?: string[]; name?: string }[]
	tty?: string | null
}

/** What this host remembers between refreshes, because herdr forgets it the moment the
 *  agent exits and a closed session is exactly when it is wanted. Keyed by pane id; panes
 *  that are gone are pruned on every refresh. */
export type Memory = { claude: Set<string>; last: Map<string, string> }
export const newMemory = (): Memory => ({ claude: new Set(), last: new Map() })

/** A pane's size, for drawing its screen. */
export type Size = { rows?: number; columns?: number }

const base = (s: string) => s.replace(/^.*[\\/]/, '').replace(/\.exe$/i, '')

/**
 * Nothing but a shell in the foreground: no job owns the terminal, so typing a command
 * takes nothing over. A job the shell runs (claude, vim, a build) gets its own process
 * group, so the test is the foreground GROUP being the shell's.
 *
 * Not "the shell is the only foreground process", which was tried first and is wrong: the
 * shell's prompt runs its helpers in its own group. Sampled every 0.4s on a pane sitting at
 * a prompt on this Mac, the list held `git`, `node`, `printf`, `tail` and subshells beside
 * zsh in 6 of 8 samples, and a fresh pane showed oh-my-zsh's `curl` the same way. Requiring
 * the shell alone called an idle prompt busy most of the time.
 *
 * Only when herdr gives no group (it says "when available") does the list decide, and then
 * strictly, since nothing else can tell a helper from a job.
 */
export function idleShell(p: HProcs | undefined): boolean {
	if (!p?.shell_pid) return false
	if (p.foreground_process_group_id != null) return p.foreground_process_group_id === p.shell_pid
	return (p.foreground_processes ?? []).every((f) => f.pid === p.shell_pid)
}

/** What herdr's pane list alone says about Claude being in a pane, before any process is
 *  asked about: its own agent detection, or Claude Code's own title. Not any title with
 *  "claude" in it: a shell's title is usually `user@host:<cwd>`, and measured here every
 *  scratch pane matched through its path (`/private/tmp/claude-501/…`), which marked plain
 *  shells as Claude's and asked about their processes every refresh. */
export const claudeHint = (pane: HPane) => pane.agent === 'claude' || /\bClaude Code\b/.test(pane.terminal_title_stripped ?? '')

const ranClaude = (pane: HPane, procs: HProcs | undefined) =>
	claudeHint(pane) || (procs?.foreground_processes ?? []).some((f) => base(f.argv0 ?? f.argv?.[0] ?? '') === 'claude')

/**
 * The pane's terminal size. Rows are herdr's `viewport_rows`, which matched `stty size`
 * in every pane measured. Columns are NOT in any reply, and the layout rect is not them:
 * measured `stty size` against the rect — an unsplit 120-wide rect was 119 columns, split
 * 60-wide rects were 57, and a pane split while no client was attached kept its old 119
 * columns under a new 60-wide rect. So the rect minus its border is only a floor; the
 * screen's widest line (ansigrid raises to it) is the better witness.
 */
function sizeOf(pane: HPane, layouts: HLayout[]): Size {
	const lay = layouts.find((l) => l.tab_id === pane.tab_id)
	const rect = lay?.panes?.find((p) => p.pane_id === pane.pane_id)?.rect
	const border = (lay?.panes?.length ?? 1) > 1 ? 3 : 1
	return {
		...(pane.scroll?.viewport_rows ? { rows: pane.scroll.viewport_rows } : {}),
		...(rect?.width && rect.width > border ? { columns: rect.width - border } : {}),
	}
}

/**
 * The Codex thread a pane's title names. herdr marks a Codex pane `agent: "codex"` but,
 * unlike Claude and Qwen, gives no `agent_session`, so the thread is found by its name:
 * Codex titles the terminal "<thread name> | <folder>" (measured on the PC, 2026-12-15:
 * "Enable background gameplay | ab089"). Only the part before the last " | " is the name.
 */
export function codexTitleName(pane: HPane): string | undefined {
	if (pane.agent !== 'codex' || pane.agent_session) return undefined
	const t = (pane.terminal_title_stripped ?? '').trim()
	const bar = t.lastIndexOf(' | ')
	return (bar > 0 ? t.slice(0, bar) : t).trim() || undefined
}

export function buildSnapshot(
	s: HSession,
	procs: Map<string, HProcs | undefined>,
	mem: Memory,
	codexByName: (name: string) => string | undefined = () => undefined,
): { snapshot: Snapshot; sizes: Map<string, Size> } {
	const panes = s.panes ?? []
	const workspaces = new Map((s.workspaces ?? []).map((w) => [w.workspace_id, w]))
	const snapshot: Snapshot = { seats: new Map(), byPid: new Map(), byTty: new Map(), shells: [] }
	const sizes = new Map<string, Size>()

	const alive = new Set(panes.map((p) => p.pane_id))
	for (const id of mem.claude) if (!alive.has(id)) mem.claude.delete(id)
	for (const id of mem.last.keys()) if (!alive.has(id)) mem.last.delete(id)

	// Sessions no live pane claims yet, placed after the live ones so a session that moved
	// panes is found where it is, not where it was.
	const remembered: [string, Seat][] = []

	for (const pane of panes) {
		const ws = workspaces.get(pane.workspace_id)
		const pr = procs.get(pane.pane_id)
		const siblings: PaneInfo[] = panes
			.filter((p) => p.tab_id === pane.tab_id)
			.map((p) => ({
				surface: p.pane_id,
				title: String(p.label || p.terminal_title_stripped || 'terminal').slice(0, 40),
				...(p.foreground_cwd || p.cwd ? { dir: String(p.foreground_cwd || p.cwd) } : {}),
			}))
		const seat: Seat = {
			host: 'herdr',
			// herdr numbers its workspaces as it shows them in the sidebar, as cmux numbers
			// tabs for ⌘N; 0 only if a reply ever lacks it.
			tab: ws?.number ?? 0,
			workspace: pane.workspace_id,
			// `done` is herdr's "finished and nobody has looked yet"; `idle` is after a look.
			unread: (ws?.agent_status ?? pane.agent_status) === 'done',
			surface: pane.pane_id,
			panes: siblings,
		}
		sizes.set(pane.pane_id, sizeOf(pane, s.layouts ?? []))

		if (ranClaude(pane, pr)) mem.claude.add(pane.pane_id)
		const live = pane.agent_session?.kind === 'id' && pane.agent_session.agent === 'claude' ? pane.agent_session.value : undefined
		// Qwen Code's herdr integration reports its session id the same way, as `agent:
		// "qwen"`. Seated only while herdr reports it, and never remembered: `mem.last` is
		// what reopens a conversation in a pane with `claude --resume <id>`, so a Qwen id in
		// it would ask Claude Code to resume a conversation it has never seen.
		const qwen = pane.agent_session?.kind === 'id' && pane.agent_session.agent === 'qwen' ? pane.agent_session.value : undefined
		const status = pane.agent_status && pane.agent_status !== 'unknown' ? { status: pane.agent_status } : {}
		if (live) {
			mem.last.set(pane.pane_id, live)
			snapshot.seats.set(live, { ...seat, live: true })
		} else {
			if (qwen) snapshot.seats.set(qwen, { ...seat, live: true, ...status })
			// Seated while herdr shows it, never remembered, for the same reason as Qwen.
			const named = codexTitleName(pane)
			const thread = named ? codexByName(named) : undefined
			if (thread) snapshot.seats.set(thread, { ...seat, live: true, ...status })
			// Unchanged by a Qwen Code running here: a Claude conversation that last ran in
			// this pane keeps its remembered seat, exactly as before Qwen was read at all.
			if (mem.last.has(pane.pane_id)) remembered.push([mem.last.get(pane.pane_id)!, seat])
		}

		// Every foreground process, not just the group leader: the leader is the agent, but
		// its MCP servers share the group (measured: codebase-memory-mcp beside claude), and
		// mapping them too costs nothing since no registry names them.
		for (const f of pr?.foreground_processes ?? []) if (f.pid && f.pid !== pr?.shell_pid) snapshot.byPid.set(f.pid, seat)
		if (pr?.tty) {
			snapshot.byTty.set(pr.tty, seat)
			snapshot.byTty.set(pr.tty.replace(/^\/dev\//, ''), seat)
		}

		// A pane whose processes were not asked about (one Claude never ran in: see refresh in
		// index.ts) is not idle as far as anyone can tell, which only ever means "not borrowed".
		const dir = pane.foreground_cwd || pane.cwd
		if (dir) {
			const shell: Shell = { at: seat, dir, idle: idleShell(pr), hadClaude: mem.claude.has(pane.pane_id) }
			const last = mem.last.get(pane.pane_id)
			snapshot.shells.push(last ? { ...shell, lastSession: last } : shell)
		}
	}
	for (const [id, seat] of remembered) if (!snapshot.seats.has(id)) snapshot.seats.set(id, seat)
	return { snapshot, sizes }
}
