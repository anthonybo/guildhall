/**
 * Driving a session's real terminal, rather than watching it.
 *
 * Everything else in guildhall reads. This file is the one exception, and it is
 * deliberately the only one: if it is not called, the program cannot change
 * anything, which keeps "is this still read-only?" a question with a one-file
 * answer.
 *
 * It works through the session's terminal host (src/terminal/) — reading what its
 * terminal actually shows, typing into it. That drives the terminal you already have
 * open, which is the point. The alternative, `claude -p --resume <id>`, starts a SECOND
 * process on the same transcript: two writers on one conversation, and nothing appears
 * on your own screen.
 *
 * What may be asked is decided HERE, the same for every host: which keys, which
 * directories, which command is typed. How it reaches a terminal is the host's. So the
 * one-file answer now has a second part — the hosts under src/terminal/ type, and only
 * when this file or ask.ts asks them to.
 *
 * What this deliberately does not do:
 *
 *  - answer a permission prompt. A remote caller that can approve tool use has
 *    escalated itself to running arbitrary commands, so `y` and its friends are
 *    refused and the prompt has to be answered by a person at the machine.
 *  - address a terminal by position. cmux's `workspace:N` refs are not in tab
 *    order, so a number would eventually type into the wrong project's terminal.
 *    Only the id from the session map is accepted, and its host checks it.
 */
import { execFile } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { existsSync } from 'node:fs'
import { spawnAllowed } from './data/projects.ts'
import { type HostName, type KeyName, type PaneRef, type Result, addressable, firstHost, hostOf, paneOf } from './terminal/index.ts'

/** How long the codex CLI is given. The same clock, and the same override, the cmux calls
 *  use (terminal/cmux/rpc.ts): it is one setting from the tests' side. */
const TIMEOUT = Number(process.env.GUILDHALL_CMUX_TIMEOUT) || 5000

/**
 * Keys that would answer a prompt rather than type into one.
 *
 * Claude Code's permission prompts accept a bare letter or Enter, and the whole
 * safety story here rests on a person being the one who approves tool use. A
 * remote `send-key y` is indistinguishable from consent, so this refuses to
 * carry one. Enter is allowed only as the submit that follows text this same
 * process just sent — see `ask` — never on its own.
 */
const REFUSED = new Set(['y', 'n', 'a', 'd', 'Y', 'N', 'A', 'D', 'Tab', 'Escape', 'Esc'])

export type { Result } from './terminal/index.ts'

/** A Claude session id, a Codex thread id: what this file lets reach a command line. */
export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

/** A terminal to drive: a session row, a seat, a pane, or a bare workspace id. */
type Where = string | { host?: HostName; workspace: string; surface?: string }

/** The pane `where` names, if its host would take its ids — see `Host.addresses`. */
function target(where: Where): PaneRef | null {
	const pane = paneOf(where)
	return pane && addressable(pane) ? pane : null
}

/**
 * Start a new Claude Code session in `dir`, in its own tab of the first host.
 *
 * The one thing here that creates something rather than talking to something
 * that already exists, and it is the most powerful call in the program: a session
 * can edit files and run commands, so being able to start one is being able to do
 * both. It is guarded exactly like typing — control on, loopback or tailnet only,
 * control password — and additionally the directory must be one the SERVER
 * offered. A path taken from the request would be arbitrary code execution in a
 * text field.
 *
 * The host does the work: a new tab with the right cwd, running `claude` in it,
 * without taking the desktop's foreground (see `spawn` in terminal/cmux/index.ts).
 *
 * Nothing is passed as a prompt. The session comes up empty and you type into it
 * through the terminal panel like any other, which is deliberate — it means the
 * first message goes through the same guarded path as every other message, and
 * Claude Code names the session from it exactly as it does normally.
 */
export async function spawn(dir: string, title = 'new session', resume?: string): Promise<Result & { pane?: PaneRef }> {
	if (!spawnAllowed(dir)) return { ok: false, error: 'not a directory this machine offered' }
	// A session id, or nothing. Validated to a UUID before it can reach a command line for
	// the same reason `ask` validates a workspace: this string becomes an argument to a
	// process, and the one rule this file has is that nothing the browser sends is trusted
	// as a path or as an argument.
	if (resume !== undefined && !UUID.test(resume)) return { ok: false, error: 'not a session id' }
	// A title cmux will accept as a tab name and nothing more. The session renames
	// itself once the conversation has a subject, which is the point.
	const name = title.replace(/[^\w .-]/g, '').slice(0, 40) || 'new session'
	// Returns as soon as cmux has made the tab. It does NOT wait to see whether the
	// session came up usable, and that is deliberate after trying the alternative.
	//
	// Some directories open a modal instead of a prompt — "Is this a project you
	// created or one you trust?", or a settings-permissions confirmation — and
	// guildhall refuses to answer prompts remotely on purpose, so a session stuck
	// behind one cannot be used from a phone. Detecting that here looked easy and is
	// not: `claude` takes 25-30 seconds to draw its first screen, so a probe a few
	// seconds after creation reads a blank terminal and reports success. Measured —
	// a 3.5s check passed a session that was sitting on the trust prompt.
	//
	// Waiting the full half-minute inside the request is worse: it holds an HTTP
	// connection open past the client's own timeout to answer a question the client
	// can answer better. So the wait belongs there — the browser is already watching
	// the feed for the new row, and if it never arrives it says why.
	//
	// Predicting it from `~/.claude.json` was tried first and does not work either;
	// the flag disagrees with reality in both directions. See data/projects.ts.
	//
	// `--resume <id>` picks up the conversation that transcript belongs to, rather than
	// starting an empty one. This is the whole difference between "open a session" and
	// "open THAT session", and it is why closing one on the machine no longer means losing
	// your way back to it from a phone.
	// A new session is given its id up front (`--session-id`), so the row it shows as while
	// it waits on a prompt (data/starting.ts) and the row it becomes once registered are the
	// same session — the terminal opened on one does not lose its target to the other.
	const cmd = resume ? `claude --resume ${resume}` : `claude --session-id ${newSessionId()}`
	// The new tab's workspace goes back as `text`: the browser waits for the row carrying
	// THAT workspace, never for "a row in that directory" (see the host's spawn). The pane
	// goes back too, for `trustNew`: herdr will not press a key into a ref with no pane in
	// it, and the workspace id alone left a new project's trust prompt unanswered there.
	const made = await firstHost().spawn(dir, name, cmd)
	return made.ok ? { ok: true, text: made.text, ...(made.pane ? { pane: made.pane } : {}) } : made
}

/**
 * Start a session in a tab that already exists — resuming a closed one in the tab it left
 * behind, or a new one in the project's own tab — instead of making another tab.
 *
 * The one place guildhall types a command into a shell, so it is a single command built
 * here, never text from the browser: a `cd` to a directory `spawnAllowed` offers, then
 * `claude --resume` or `--session-id` with an id that must be a UUID. The caller picked the
 * pane because a snapshot said its foreground was a bare shell (`resumableSeat`,
 * `paneToStartIn`); this asks the host again right before typing (`Host.idleNow`), which is
 * what keeps the keystrokes from landing in an editor or a build.
 *
 * The `cd` is because `claude --resume` looks the conversation up under the CURRENT
 * directory's project, and the tab's shell may have wandered since.
 */
export async function startIn(where: Where, dir: string, id: string, resume: boolean): Promise<Result & { typed: boolean }> {
	if (!spawnAllowed(dir)) return { ok: false, error: 'not a directory this machine offered', typed: false }
	if (!UUID.test(id)) return { ok: false, error: 'not a session id', typed: false }
	if (!typable(dir)) return { ok: false, error: 'a directory name this cannot type safely', typed: false }
	const pane = paneOf(where)
	const host = pane && hostOf(pane.host)
	if (!pane || !host) return { ok: false, error: 'not a workspace id', typed: false }
	// Asked BEFORE typing whether this pane is still there. cmux checks which pane
	// answered only after the call, and for typing that is after the keys went in: a pane
	// id gone stale since cmux last wrote its state falls back to the FOCUSED pane, which
	// may be a live session or whatever you are typing into. A read is harmless wherever
	// it lands, and refuses the same way.
	const there = await host.grid(pane)
	if (!there.ok) return { ...there, typed: false }
	// And asked again, now, whether its foreground is still a bare shell. The caller's
	// `Shell.idle` came from a snapshot that can be seconds old (herdr's is a background
	// refresh — idle=true was measured 1.5s after `sleep 8` started), and an editor opened
	// since would take the `cd … && claude …` as keystrokes. Refused untyped, the caller
	// opens a new tab instead, exactly as for a pane that has gone.
	if (!(await host.idleNow(pane))) return { ok: false, error: 'that pane is busy now', typed: false }
	// ^E^U first: to the end of the line, then clear it. An idle shell can still hold a
	// half-typed command, and without this the `cd` would be appended to it and the
	// shell would run the two glued together.
	return { ...(await host.input(pane, `\x05\x15cd '${dir}' && claude ${resume ? '--resume' : '--session-id'} ${id}\r`)), typed: true }
}

/**
 * Whether `startIn` can type this directory. Single-quoted for the shell, so nothing in a
 * path is interpreted; a path holding a quote or any non-printing character is refused
 * rather than escaped — and the caller opens a new tab for it instead, as it always did.
 * DEL and the C1 range count: a line editor takes DEL as backspace, which could erase the
 * opening quote and leave the rest of the name to the shell.
 */
export const typable = (dir: string) => !/['\u0000-\u001f\u007f-\u009f]/.test(dir)

/** A fresh session id, for `startIn` and `spawn` alike. */
export const newSessionId = () => randomUUID()

/**
 * Say yes to "Is this a project you created or one you trust?" — ONLY for a folder
 * guildhall made itself, a moment ago, empty, because it was asked to.
 *
 * Every new folder opens on that prompt, with "No, exit" highlighted. From a phone
 * the obvious move is ⏎, which closes the session that was just asked for. There is
 * nothing in a folder created seconds ago to distrust, so this answers it: ▼ to the
 * yes, read the screen again, and Enter only if the yes is what the caret is on.
 *
 * Watched for a minute because `claude` takes 25-30 seconds to draw anything (see
 * spawn). Stops as soon as the prompt is answered or an input box appears instead.
 * Measured on a scratch folder: ▼ then Enter on this prompt led to a ready session.
 */
export async function trustNew(
	where: Where,
	io: { read: (pane: PaneRef, lines: number) => Promise<Result>; press: (pane: PaneRef, key: KeyName) => Promise<Result>; wait: (ms: number) => Promise<unknown> } = {
		read: (pane, lines) => hostOf(pane.host)!.text(pane, lines),
		press: (pane, key) => hostOf(pane.host)!.key(pane, key),
		wait: (ms) => new Promise((r) => setTimeout(r, ms)),
	},
) {
	// Refused before anything is read: a malformed id would otherwise be polled for a minute.
	const pane = target(where)
	if (!pane) return false
	const ASKING = /Is this a project you created or one you trust\?/
	for (let t = 0; t < 30; t++) {
		await io.wait(2000)
		const screen = await io.read(pane, 40)
		if (!screen.ok) continue
		if (!ASKING.test(screen.text)) {
			// A prompt line between rules means the session is past any question.
			if (/^\s*─{20,}[\s\S]*❯[\s\S]*─{20,}/m.test(screen.text)) return false
			continue
		}
		await io.press(pane, 'down')
		await io.wait(300)
		const moved = await io.read(pane, 40)
		if (!moved.ok || !/❯\s*Yes, I trust this folder/.test(moved.text)) return false
		return (await io.press(pane, 'enter')).ok
	}
	return false
}

/**
 * The keys a phone may press: four a selection prompt needs, and a few named shortcuts.
 *
 * Claude Code asks a lot of questions as a list you move a caret through —
 * plan choices, `AskUserQuestion`, and permission requests all render the same
 * way. From a phone there was no way to answer any of them, which meant the one
 * moment a session most needs you was the one moment you could do nothing.
 *
 * Not a general keyboard: no text, no letters, nothing that could type a command into a
 * shell that happens to be at a prompt. Moving a caret and confirming are the whole
 * vocabulary of answering a question.
 *
 * And Claude Code's own shortcuts, for the moments it tells you to press one. Asked for
 * from a phone, which has no ctrl or shift to send them with. Still a closed list of named
 * keys, and each was pressed on a scratch session and seen to do its job:
 *
 *  - ctrl+enter sends a queued message now, interrupting the turn in progress.
 *  - shift+tab cycles the permission mode: manual, accept edits, plan, auto.
 *  - ctrl+b moves a running shell command to the background.
 *  - ctrl+o opens and closes the detailed transcript.
 *
 * ctrl+c and ctrl+d are left out on purpose: twice ctrl+c quits Claude Code, and a
 * ctrl+d at a shell prompt closes the shell.
 *
 * The list is HERE and not in a host, so it is one list whatever the terminal: `KeyName`
 * has more keys than this, for hosts' own use, and no client reaches them. How each key
 * is encoded is the host's — see `key` in terminal/cmux/index.ts.
 */
const ANSWERABLE = new Set<string>(['up', 'down', 'enter', 'escape', 'ctrl+enter', 'shift+tab', 'ctrl+b', 'ctrl+o'] satisfies KeyName[])

export async function press(where: Where, key: string): Promise<Result> {
	const pane = target(where)
	if (!pane) return { ok: false, error: 'not a workspace id' }
	const name = String(key).toLowerCase()
	if (!ANSWERABLE.has(name)) return { ok: false, error: `not an answerable key: ${String(key).slice(0, 20)}` }
	return hostOf(pane.host)!.key(pane, name as KeyName)
}

/** Exposed for the tests: whether a key would be refused as an approval. */
export const refuses = (key: string) => REFUSED.has(key)

/**
 * Where the codex CLI is, for the same reason CMUX is resolved rather than assumed:
 * launchd starts this program with almost no environment, so PATH is not usable.
 */
const CODEX = (() => {
	const set = process.env.GUILDHALL_CODEX
	if (set) return set
	const home = process.env.HOME ?? ''
	for (const c of [`${home}/.local/bin/codex`, '/usr/local/bin/codex', '/opt/homebrew/bin/codex']) {
		if (existsSync(c)) return c
	}
	return 'codex' // fall back to PATH; the caller reports the failure either way
})()

/**
 * Queue a message into a Codex thread.
 *
 * `codex queue --thread <uuid> --message <text>`, which is a documented subcommand
 * rather than the app-server protocol — that turned out to be unreachable, and this
 * needs no daemon, no handshake and no long-lived connection. See docs/codex.md.
 *
 * The UUID is validated before the process is spawned, which is this project's rule
 * about driving an agent CLI and it was written in blood: `cmux send` with an empty
 * or unmatched target does not refuse, it falls back to whatever surface is FOCUSED,
 * and that typed test strings into a live session twice.
 *
 * `codex queue` is better behaved — measured, an empty `--thread` answers "No active
 * session found matching ''" and exits 1, rather than picking something — but the
 * check stays, because the guarantee that matters is the one this side enforces.
 *
 * The EXIT STATUS is trustworthy here, which is worth stating because the last time
 * an agent CLI's status was trusted in this project it was read after a pipe and
 * reported `head`'s. Measured directly: 1 for a thread that does not exist, 2 for a
 * missing argument, 0 on success.
 */
export async function askCodex(thread: string, text: string): Promise<Result> {
	if (!UUID.test(thread)) return { ok: false, error: 'not a thread id' }
	const body = text.trim()
	if (!body) return { ok: false, error: 'nothing to send' }
	// One line, as with `ask`: a newline would submit early and run the remainder as
	// its own turn, which is never what somebody typing into a box meant.
	if (/[\r\n]/.test(body)) return { ok: false, error: 'send one line at a time' }
	if (body.length > 4000) return { ok: false, error: 'too long' }
	// No control characters, and a NUL is why this line exists.
	//
	// `execFile` REJECTS an argv element containing a NUL, and it does so by throwing
	// synchronously inside the promise executor — so the promise rejects, and the
	// request handler in serve.ts has nothing to catch it. Node exits. One POST with a
	// NUL in the message took the whole server down, and because the announcement fires
	// after the await, it was the one send a remote caller could make with no trace of
	// it at all.
	//
	// The cmux path is immune by accident rather than design: `ask` puts the text inside
	// `JSON.stringify`, so a NUL becomes six harmless characters. This path hands the
	// string straight to argv, so it has to say no itself.
	//
	// Everything below 0x20 except nothing, plus 0x7f: a message is one line of text.
	// eslint-disable-next-line no-control-regex
	if (/[\u0000-\u001f\u007f]/.test(body)) return { ok: false, error: 'no control characters' }
	return new Promise((resolve) => {
		execFile(
			CODEX,
			// `--message=<text>`, not `--message <text>`.
			//
			// As two arguments, clap reads a body beginning with a dash as a flag and
			// refuses the whole call: "a value is required for '--message <TEXT>'". So a
			// legitimate message starting with a hyphen could never be sent, and the browser
			// got a parser error rather than a send. Attached with `=`, the value is
			// unambiguous whatever it starts with. This is not an injection fix — execFile
			// takes an args array and there is no shell — it is about a message nobody
			// could send.
			['queue', '--thread', thread, `--message=${body}`],
			{ timeout: TIMEOUT, maxBuffer: 4 << 20, windowsHide: true },
			(err, stdout, stderr) => {
				// Its own words on failure. "no rollout found for thread id …" tells somebody
				// what went wrong; "failed" does not.
				if (err) return resolve({ ok: false, error: (stderr || stdout || err.message || 'failed').trim().slice(0, 200) })
				resolve({ ok: true, text: stdout })
			},
		)
	})
}
