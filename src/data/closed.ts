/**
 * Sessions you have closed, and could open again.
 *
 * The room shows what is RUNNING. A session you close to free up a machine leaves no trace
 * in it at all — and from a phone the only thing on offer was starting a NEW session, which
 * is not the same thing and loses the conversation. This is the other half: the ones that
 * have a transcript on disk and no process attached.
 *
 * EVERYTHING HERE IS READ FROM WHAT CLAUDE CODE ALREADY WROTE. A transcript carries its own
 * `cwd` and its opening prompt, so a closed session can name itself and say where it ran
 * without guildhall keeping any bookkeeping of its own. That matters because the mapping
 * this project got wrong before — matching a session to a tab by DIRECTORY — was wrong
 * precisely because it inferred rather than read.
 *
 * THE ALLOWLIST IS THE SAME ONE SPAWNING USES. Resuming runs `claude` in a directory, which
 * is the same act as starting a session there, so it is gated the same way rather than on
 * the weaker ground of "this directory used to have a session in it".
 */
import fs from 'node:fs'
import path from 'node:path'
import { type Seat, type Shell, type Snapshots, seatsOf, shellsOf, snapshots } from '../terminal/index.ts'
import { spawnAllowed } from './projects.ts'
import { startingSessions } from './starting.ts'
import { liveSessions } from './registry.ts'
import { transcriptIndex } from './transcript.ts'

export type Closed = {
	/** The session id `claude --resume` takes. */
	id: string
	cwd: string
	proj: string
	/** When the transcript was last written — how long ago the session was used. */
	at: number
	/** Its title as Claude Code named it, else the opening prompt — what makes one closed
	 *  session tell itself from another. */
	title: string
	/** The cmux tab it left behind, when it will be resumed there rather than in a new one. */
	tab?: number
}

/**
 * How much of a transcript to read looking for the directory and the first prompt.
 *
 * Both live in the opening lines, and these files reach 22MB on this machine — reading one
 * whole to find something in its first kilobyte would make opening a picker cost tens of
 * megabytes of IO.
 */
const HEAD = 64 * 1024
/** Beyond this a session is unlikely to be one you meant to come back to, and the list
 *  stops being a list you can read. */
const MAX_AGE = 30 * 24 * 3600 * 1000

/** Cheap identity for a transcript: if neither has moved, the parse is still good. */
type Cached = { size: number; at: number; head: { cwd: string; title: string } | null }
const cache = new Map<string, Cached>()

/**
 * A transcript's title as a closed-session list would show it: Claude's own, else the opening
 * prompt. For a live session in the home folder that Claude has not titled yet, whose only
 * other name is the folder code ("c--users-<user>"), identical for every session there.
 * Cached on the file's size and time, as the closed list is.
 */
export function openingTitle(file: string): string {
	let st: fs.Stats
	try {
		st = fs.statSync(file)
	} catch {
		return ''
	}
	const was = cache.get(file)
	const head = was && was.size === st.size && was.at === st.mtimeMs ? was.head : describe(file)
	cache.set(file, { size: st.size, at: st.mtimeMs, head })
	return head?.title ?? ''
}

/** `HEAD` bytes from the start of a file, or from its end, without reading the rest. */
function sliceOf(file: string, fromEnd = false): string {
	let fd: number | undefined
	try {
		fd = fs.openSync(file, 'r')
		const at = fromEnd ? Math.max(0, fs.fstatSync(fd).size - HEAD) : 0
		const buf = Buffer.alloc(HEAD)
		const n = fs.readSync(fd, buf, 0, HEAD, at)
		return buf.subarray(0, n).toString('utf8')
	} catch {
		return ''
	} finally {
		if (fd !== undefined) try { fs.closeSync(fd) } catch {}
	}
}

/**
 * The name Claude Code files a directory's transcripts under: `/Users/x/my.app` is
 * `-Users-x-my-app`. Measured against every transcript folder on this machine.
 */
const folderOf = (dir: string) => dir.replace(/[^a-zA-Z0-9]/g, '-')

/**
 * Every directory a transcript's tail records, newest first, and the title Claude Code
 * gave it (`ai-title`) — the name you know a session by, not its opening prompt, which can
 * be a pasted log.
 */
function ending(file: string): { cwds: string[]; aiTitle: string } {
	const cwds: string[] = []
	let aiTitle = ''
	const lines = sliceOf(file, true).split('\n')
	for (let i = lines.length - 1; i >= 0; i--) {
		// The first line of a tail read starts mid-record; it fails to parse and is skipped.
		let j: Record<string, unknown>
		try {
			j = JSON.parse(lines[i])
		} catch {
			continue
		}
		if (typeof j.cwd === 'string' && !cwds.includes(j.cwd)) cwds.push(j.cwd)
		if (!aiTitle && j.type === 'ai-title' && typeof j.aiTitle === 'string') aiTitle = j.aiTitle
	}
	return { cwds, aiTitle }
}

/**
 * The directory to reopen a session in, and what it is called.
 *
 * THE DIRECTORY IS THE ONE ITS TRANSCRIPT IS FILED UNDER. `claude --resume` finds a
 * conversation through the current directory's project folder, so reopening anywhere else
 * finds nothing. Neither end of the file is reliable on its own — measured across the 23
 * transcripts here from the last 30 days: the tail's `cwd` named a different folder in 6
 * (sessions started in `~/projects` that `cd`'d into a project), and the head's in 4 (a
 * session that moved gets a new file under its new folder, opening with the old history).
 * So whichever recorded directory matches the folder wins, newest first; failing that, the
 * opening one, as before.
 */
function describe(file: string): { cwd: string; title: string } | null {
	const end = ending(file)
	const folder = path.basename(path.dirname(file))
	let cwd = ''
	let title = ''
	let aiTitle = end.aiTitle
	for (const line of sliceOf(file).split('\n')) {
		if (!line) continue
		let j: Record<string, unknown>
		try {
			j = JSON.parse(line)
		} catch {
			// A truncated last line is expected — the read stops mid-file by design.
			continue
		}
		if (!cwd && typeof j.cwd === 'string') cwd = j.cwd
		// A long session's title can be written early and scroll out of the tail.
		if (!aiTitle && j.type === 'ai-title' && typeof j.aiTitle === 'string') aiTitle = j.aiTitle
		if (!title && j.type === 'user') {
			const c = (j.message as { content?: unknown } | undefined)?.content
			const text = typeof c === 'string' ? c : Array.isArray(c) ? ((c.find((x) => (x as { type?: string }).type === 'text') as { text?: string } | undefined)?.text ?? '') : ''
			// Skip the synthetic openers Claude Code writes — a command stub or a pasted
			// system block is not what the session was about.
			if (text && !text.startsWith('<') && !text.startsWith('Caveat:')) title = text.replace(/\s+/g, ' ').trim()
		}
		if (cwd && title && aiTitle) break
	}
	cwd = [...end.cwds, cwd].find((d) => folderOf(d) === folder) ?? cwd
	return cwd ? { cwd, title: aiTitle || title } : null
}

/**
 * The cmux pane a closed session can be resumed in, if it left one behind.
 *
 * cmux keeps a tab after the Claude in it exits, and remembers which conversation was
 * there (`resumeBinding`). After a cmux restart that is most of them: measured here, tab
 * 15 still named a project's last conversation and held nothing but an idle zsh. Opening
 * a second tab for it beside the first is what made "it should be in cmux" true and
 * unreachable at once.
 *
 * Only a pane whose foreground is a bare shell — `Shell.idle`, which cmux decides by its
 * tty (`idleShell` in data/starting.ts). Asked again at the moment of resuming, from a
 * fresh snapshot, never taken from the browser, because the pane could have changed since
 * the list was drawn.
 */
export function resumableSeat(id: string, snaps: Snapshots = snapshots()): Seat | undefined {
	const at = seatsOf(snaps).get(id)
	if (!at?.surface) return undefined
	const shell = shellsOf(snaps).find((p) => p.at.host === at.host && p.at.surface === at.surface)
	return shell?.idle ? at : undefined
}

/**
 * A pane in a project's existing cmux tab to start a NEW session in, if there is one.
 *
 * A project's tab outlives its conversations: Claude Code deletes transcripts after 30 days,
 * and measured here five tabs still named conversations whose files were gone, each sitting
 * at an idle shell in its project. Starting fresh in a new tab beside that one is the same
 * duplication as resuming in a new tab.
 *
 * Only a pane Claude has run in before, and only while it is a bare shell (`Shell.idle`). A
 * plain shell tab in the same folder is not one: it may be the one you keep for yourself,
 * and typing a `claude` command into it would take it over. A pane whose directory its
 * host does not know is never a match: `path.resolve('')` is this process's own cwd.
 */
export function paneToStartIn(dir: string, panes: Shell[] = shellsOf()): Seat | undefined {
	return panes.find((p) => p.hadClaude && p.dir && path.resolve(p.dir) === path.resolve(dir) && p.idle)?.at
}

/**
 * Closed sessions, newest first.
 *
 * `live` is passed in rather than read here so a caller that already has the session list
 * does not pay for the registry twice, and so a test can drive it with no registry at all.
 */
export function closedSessions(
	// A `claude --resume X` stuck on a prompt has not registered, but X is open all the
	// same — offering it here would start a second process on the same conversation.
	live: Iterable<string> = [...liveSessions().map((s) => s.sessionId), ...startingSessions().map((s) => s.id)],
	now = Date.now(),
	max = 12,
	// One snapshot for the whole list, not one per transcript — and so one `ps` at most,
	// which a snapshot makes only when a pane's `idle` is first read (terminal/cmux/state.ts).
	seatOf: (id: string) => Seat | undefined = ((snaps) => (id: string) => resumableSeat(id, snaps))(snapshots()),
): Closed[] {
	const running = new Set(live)
	const out: Closed[] = []
	for (const [id, file] of transcriptIndex()) {
		if (running.has(id)) continue
		let st: fs.Stats
		try {
			st = fs.statSync(file)
		} catch {
			continue
		}
		if (now - st.mtimeMs > MAX_AGE) continue
		const was = cache.get(file)
		const head = was && was.size === st.size && was.at === st.mtimeMs ? was.head : describe(file)
		cache.set(file, { size: st.size, at: st.mtimeMs, head })
		if (!head) continue
		// Same gate as spawning, for the same reason: this starts a process in a directory.
		if (!spawnAllowed(head.cwd)) continue
		out.push({ id, cwd: head.cwd, proj: path.basename(head.cwd), at: st.mtimeMs, title: head.title || 'no opening prompt' })
	}
	// Newest first: the one you just closed is the one you are most likely to want.
	out.sort((a, b) => b.at - a.at)
	// Forget transcripts that have gone away, or this grows for the life of a program meant
	// to be left running for days — the rule `keepOnly` and `prune` already follow.
	if (cache.size > 200) for (const k of [...cache.keys()]) if (!fs.existsSync(k)) cache.delete(k)
	/**
	 * Every one still sitting in its cmux tab, however old, then the newest of the rest.
	 *
	 * The tab check used to run only on the newest twelve, so a session whose tab is right
	 * there in cmux fell off the list for being a week old — exactly the one you would
	 * expect to find, because you can see its tab. Only sessions cmux names reach `ps`
	 * (see the default `seatOf`), so checking all of them stays cheap.
	 */
	const inTab: Closed[] = []
	const rest: Closed[] = []
	for (const c of out) {
		const at = seatOf(c.id)
		if (at) inTab.push({ ...c, tab: at.tab })
		else rest.push(c)
	}
	return [...inTab, ...rest.slice(0, max)]
}
