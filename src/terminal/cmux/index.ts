/**
 * cmux, as a `Host` (src/terminal/host.ts).
 *
 * Everything guildhall does to a cmux terminal is assembled here from the files beside
 * it: rpc.ts talks to cmux, reach.ts decides whether this process may, state.ts reads
 * where every session is, fit.ts and reveal.ts size panes, tabs.ts brings a tab forward.
 * What a caller may ask for — which keys, which directories, which commands — is decided
 * outside this folder (control.ts, ask.ts), so it is the same for every host.
 */
import type { Host, KeyName, PaneRef, Result } from '../host.ts'
import { fitOff, fitOn, releaseLeftovers, sweep } from './fit.ts'
import { reachSoon } from './reach.ts'
import { sizeOffScreen } from './reveal.ts'
import { paneParams, readGrid, readScreen, rpcAt, run, uuidOfRef } from './rpc.ts'
import { idleNow, snapshot } from './state.ts'
import { jump } from './tabs.ts'

/** The escape byte, written as an escape rather than embedded raw: a literal
 *  0x1b in the source is invisible in every editor and diff. */
const ESC = '\u001b'

/**
 * Keys as raw terminal input, through `terminal.input`.
 *
 * Raw escape sequences rather than `send-key`, for the same reason `ask` types through
 * `terminal.input`: it is verified, it passes bytes through untouched, and it does not
 * interpret anything on the way. Confirmed against a live prompt — `\x1b[B` moved the
 * caret from the first option to the second and `\x1b[A` moved it back.
 *
 * `tab` and `ctrl+u` are here because `KeyName` has them; no route sends either (see
 * `ANSWERABLE` in control.ts), so adding them changed nothing a client can do.
 */
const RAW: Partial<Record<KeyName, string>> = {
	up: `${ESC}[A`,
	down: `${ESC}[B`,
	enter: '\r',
	escape: ESC,
	tab: '\t',
	'ctrl+u': '\x15',
}

/**
 * Claude Code's own shortcuts, through `surface.send_key`, not raw bytes. Once Claude Code
 * has started, cmux types `terminal.input` as keystrokes, so a raw `ESC [ Z` arrived as an
 * Escape and then the text "[Z" in the input box — measured — while the arrows above still
 * work raw. send_key names the key and lets the terminal encode it the way the program asked.
 */
const NAMED = new Set<KeyName>(['ctrl+enter', 'shift+tab', 'ctrl+b', 'ctrl+o'])

/**
 * A new tab in `dir` running `command`, which the caller has built and checked.
 *
 * cmux does the work in one call: create the workspace with the right cwd and run the
 * command in it. `--focus false` because this is usually driven from a phone and stealing
 * the desktop's foreground tab is not part of the deal.
 *
 * The UUID is the only durable handle — a `workspace:N` ref is positional and cmux's own
 * help warns those are not in tab order — but cmux no longer offers a way to ask for one at
 * creation. `--id-format both` was passed here and is not a flag any more: `workspace
 * create --help` does not list it, cmux ignores the unknown argument, and the reply is
 * `OK workspace:19` with no UUID in it. The regex below then found nothing and this
 * reported failure for a tab it had just successfully created — measured on a scratch
 * workspace. The ref is resolved through `workspace list --json`, which carries `id` and
 * `ref` side by side.
 */
async function spawn(dir: string, title: string, command: string): Promise<Result & { pane?: PaneRef }> {
	const made = await run(['workspace', 'create', '--name', title, '--cwd', dir, '--command', command, '--focus', 'false'])
	if (!made.ok) return made
	// A UUID if a future cmux prints one, else the ref it does print, resolved.
	const direct = /[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/.exec(made.text)?.[0]
	const ref = /workspace:\d+/.exec(made.text)?.[0]
	const uuid = direct ?? (ref ? await uuidOfRef(ref) : null)
	if (!uuid) return { ok: false, error: 'cmux did not report which workspace it made' }
	// The UUID goes back to the caller, and that is the whole safety story for the
	// browser: it waits for the row carrying THIS workspace, never for "a row in
	// that directory". Seven sessions share `~/projects` here, so directory
	// matching opened the terminal of whichever was busiest — an unrelated session,
	// mid-conversation, ready to receive a message meant for a new one.
	return { ok: true, text: uuid, pane: { host: 'cmux', workspace: uuid } }
}

async function key(pane: PaneRef, name: KeyName): Promise<Result> {
	if (!paneParams(pane)) return { ok: false, error: 'not a workspace id' }
	if (NAMED.has(name)) return rpcAt('surface.send_key', pane, { key: name })
	const seq = RAW[name]
	if (!seq) return { ok: false, error: `not an answerable key: ${String(name).slice(0, 20)}` }
	return rpcAt('terminal.input', pane, { text: seq })
}

/**
 * A left click at a cell of a pane, through cmux's own `terminal.mouse`.
 *
 * For the panes BESIDE a session — a backlog TUI that folds and opens items on a
 * click — which a phone has no other way to drive. cmux encodes the press and release
 * the way the program asked for, and sends nothing to a program that did not ask:
 * measured with a scratch program echoing its input, `{row, col}` (from 0) arrived as
 * `ESC[<0;col+1;row+1M` then `…m`, and the same call into a plain shell typed nothing.
 * `x`/`y` and `column` were accepted and ignored — cmux does not reject unknown keys.
 */
async function click(pane: PaneRef, row: number, col: number): Promise<Result> {
	if (!Number.isInteger(row) || !Number.isInteger(col) || row < 0 || col < 0 || row > 999 || col > 999) return { ok: false, error: 'not a cell' }
	return rpcAt('terminal.mouse', pane, { row, col })
}

export const cmux: Host = {
	name: 'cmux',
	// cmux's own two halves, what is wrong and what fixes it, as one sentence pair: the
	// words the refusal has always shown (serve/http.ts) and the menu bar reads.
	async reach() {
		const r = await reachSoon()
		return r.ok ? { ok: true } : { ok: false, why: `${r.why}. ${r.fix}` }
	},
	snapshot,
	addresses: (pane) => paneParams(pane) !== null,
	grid: (pane) => readGrid(pane),
	text: (pane, lines) => readScreen(pane, lines),
	input: (pane, text) => rpcAt('terminal.input', pane, { text }),
	key,
	// One `ps` and one read of the state file, the price the snapshot's getter already paid.
	idleNow: async (pane) => idleNow(pane.workspace, pane.surface),
	spawn,
	click,
	// Only a pane with its own UUID can be sized; reveal.ts refuses anything else itself.
	reveal: (pane) => sizeOffScreen(pane.workspace, pane.surface ?? ''),
	// `jump` is synchronous inside (it was the room's keypress handler), and stays so: the
	// call has finished by the time this resolves, exactly as it had before.
	async jump(position) {
		jump(position)
		return { ok: true, text: '' }
	},
	// Held per pane, not per client: cmux has one shared size per terminal, and fit.ts
	// keeps one viewer for it whoever asked. The client is accepted and not needed.
	fit: {
		// The route only asks for a pane it has a surface for; rpc.ts checks both ids.
		on: (pane, _client, cols, rows) => (pane.surface ? fitOn({ workspace: pane.workspace, surface: pane.surface }, cols, rows) : Promise.resolve({ ok: false, error: 'not a pane' })),
		off: (pane) => (pane.surface ? fitOff(pane.surface) : Promise.resolve({ ok: true, text: '' })),
		sweep: () => sweep(),
		leftovers: releaseLeftovers,
	},
}
