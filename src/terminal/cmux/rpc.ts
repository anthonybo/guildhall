/**
 * Talking to cmux: one process per call, every call authorized the same way, and every
 * call aimed at one pane by its UUIDs.
 *
 * Moved here from control.ts when cmux went behind `Host` (src/terminal/host.ts). What it
 * deliberately does not do is unchanged:
 *
 *  - address a workspace by position. cmux's `workspace:N` refs are not in tab order, so
 *    a number would eventually type into the wrong project's terminal. Only the UUID from
 *    the session map is accepted.
 *  - take an id it has not checked. `cmux send --workspace ""` does not refuse: an empty
 *    or unmatched target falls back to whatever surface is FOCUSED, which typed test
 *    strings into a live session twice (CLAUDE.md, "Never drive cmux by hand"). Every
 *    call goes through `paneParams` first.
 */
import { runCmux } from './reach.ts'

/** Long enough for a busy app, short enough that a hung socket is not a stall.
 *  Settable for the tests that stand a script in for cmux: in the full suite at load 80
 *  that script measured over 5s just to start, and the key test failed on the clock. */
const TIMEOUT = Number(process.env.GUILDHALL_CMUX_TIMEOUT) || 5000

export type Result = { ok: true; text: string } | { ok: false; error: string }

export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

/**
 * Every cmux call goes through reach.ts, which owns how this process is authorized.
 *
 * It used to spawn cmux with the ambient environment and nothing else. That works from a
 * cmux pane, which inherits a socket capability, and cannot work from the launchd service,
 * which inherits nothing — so the default installation could read every session and type
 * into none, and reported cmux's own error to a phone.
 */
export const run = (args: string[]): Promise<Result> => runCmux(args, TIMEOUT)

/**
 * A terminal to drive: the tab, and the pane inside it when that is known.
 *
 * The tab alone is not an address once a tab is split. cmux resolves a bare
 * `workspace_id` to whichever pane is FOCUSED, and a tab holding Claude beside a
 * second pane — a backlog TUI, as reported on a real project — sent the browser that pane's
 * screen, and would have typed messages into it. cmux records which pane holds the
 * agent (see state.ts), so the pane is named whenever it is known. Measured on a
 * scratch split: `surface_id` beside `workspace_id` reached the unfocused pane for
 * both `terminal.input` and `terminal.replay`, and each reply named that surface.
 *
 * A `PaneRef` is one of these with its host's name on; cmux ignores the name.
 */
export type Pane = { workspace: string; surface?: string }

export const paneOf = (p: string | Pane): Pane => (typeof p === 'string' ? { workspace: p } : p)

/** The cmux parameters naming exactly this terminal, or null if either id is malformed. */
export function paneParams(p: Pane): { workspace_id: string; surface_id?: string } | null {
	if (!UUID.test(p.workspace)) return null
	if (p.surface === undefined) return { workspace_id: p.workspace }
	return UUID.test(p.surface) ? { workspace_id: p.workspace, surface_id: p.surface } : null
}

/**
 * A `terminal.*` call against one pane. When a pane was named, a reply from any other
 * pane is an error — cmux has ignored a parameter it did not recognise before
 * (`workspaceId`), and the fallback is always the focused pane.
 */
export async function rpcAt(method: string, where: string | Pane, extra: Record<string, unknown> = {}): Promise<Result> {
	const p = paneOf(where)
	const params = paneParams(p)
	if (!params) return { ok: false, error: 'not a workspace id' }
	const r = await run(['rpc', method, JSON.stringify({ ...params, ...extra })])
	if (!r.ok || !p.surface) return r
	let got = ''
	try {
		got = String(JSON.parse(r.text).surface_id ?? '')
	} catch {
		return { ok: false, error: 'unreadable reply from cmux' }
	}
	return got.toUpperCase() === p.surface.toUpperCase() ? r : { ok: false, error: 'cmux answered from a different pane than the session is in' }
}

/**
 * The terminal as a styled grid: every span with its colour, weight and place.
 *
 * `read-screen` returns plain text, which loses the two things a TUI is made of
 * — colour and exact position — so Claude Code's status bar arrived as grey
 * rubble. This is the same screen as structured data: a style table, and spans
 * that each name a row, a column and a style id. Reconstructing it is exact
 * rather than approximate, because nothing was flattened on the way out.
 *
 * `terminal.replay` is not in `cmux --help`; it is in `cmux capabilities` under
 * `methods`, which is where the richer API lives.
 *
 * The parameter is `workspace_id`, snake_case. `workspaceId` is not rejected —
 * it is IGNORED, and the call returns whichever surface happens to be focused.
 * That is the worst possible failure for this feature: every session showed the
 * same screen while `send` still targeted correctly, so you could read one
 * project and type into another. Anything added here must assert it got the
 * surface it asked for; see the test.
 */
export async function readGrid(where: string | Pane): Promise<Result> {
	return rpcAt('terminal.replay', where)
}

/** What the session's terminal is showing right now, as plain text. */
export async function readScreen(where: string | Pane, lines = 120, scrollback = false): Promise<Result> {
	const p = paneOf(where)
	if (!paneParams(p)) return { ok: false, error: 'not a workspace id' }
	const args = ['read-screen', '--workspace', p.workspace, '--lines', String(Math.max(1, Math.min(2000, lines)))]
	if (p.surface) args.push('--surface', p.surface)
	if (scrollback) args.push('--scrollback')
	return run(args)
}

/**
 * The durable id behind a positional ref.
 *
 * `workspace list --json` carries `id` and `ref` on the same row, so this is a lookup
 * rather than an inference — the distinction that matters in this file, where matching a
 * session to a tab by anything approximate has gone wrong before.
 */
export async function uuidOfRef(
	ref: string,
	list = () => run(['workspace', 'list', '--json']),
	wait = (ms: number) => new Promise((r) => setTimeout(r, ms)),
): Promise<string | null> {
	// ASKED AGAIN until it shows up. cmux answers `workspace create` before the new tab is
	// in its own list: measured five times in a row, it appeared after 664, 730, 810, 1069
	// and 1242 ms. One immediate lookup found nothing and reported failure for a tab it
	// had just made — a new project came up in cmux while the phone said
	// "cmux did not report which workspace it made". Ten seconds is eight times the worst.
	for (let t = 0; t < 40; t++) {
		if (t) await wait(250)
		const listed = await list()
		if (!listed.ok) continue
		try {
			const parsed: unknown = JSON.parse(listed.text)
			const rows = (Array.isArray(parsed) ? parsed : ((parsed as { workspaces?: unknown[] })?.workspaces ?? [])) as { id?: unknown; ref?: unknown }[]
			const hit = rows.find((w) => w.ref === ref)
			if (hit) return typeof hit.id === 'string' && UUID.test(hit.id) ? hit.id : null
		} catch {
			// a half-written reply is as good as no reply: ask again
		}
	}
	return null
}
