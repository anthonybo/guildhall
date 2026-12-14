/**
 * Sessions you closed, offered back.
 *
 * The risk is offering the wrong thing: a session that is actually running, or a directory
 * this machine never said could be started in. Both would be acted on by a tap from a
 * phone, so both are asserted here rather than left to the endpoint.
 */
import assert from 'node:assert/strict'
import test, { beforeEach } from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const HOME = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-closed-'))
const ROOT = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-closed-root-'))
process.env.GUILDHALL_HOME = HOME
process.env.GUILDHALL_PROJECTS = ROOT
// No cmux here: the default tab lookup must not read the real machine's tabs.
process.env.GUILDHALL_CMUX_STATE = path.join(HOME, 'TEST-ONLY-no-cmux.json')

// Imported AFTER the environment is set: paths.ts reads it once, at load. Same shape as
// commands.test.ts, and the reason that file uses a dynamic import too.
const { closedSessions, paneToStartIn, resumableSeat } = await import('./closed.ts')

const PROJ = path.join(HOME, '.claude', 'projects', 'TEST-ONLY-slug')
const A = 'aaaaaaaa-1111-2222-3333-444444444444'
const B = 'bbbbbbbb-1111-2222-3333-444444444444'

/** A project directory the spawn allowlist will accept: a git repo under the root. */
function project(name: string) {
	const dir = path.join(ROOT, name)
	fs.mkdirSync(path.join(dir, '.git'), { recursive: true })
	return dir
}

/** A transcript laid out the way Claude Code writes one. */
function transcript(id: string, cwd: string, first = 'do the thing', ageMs = 0) {
	fs.mkdirSync(PROJ, { recursive: true })
	const lines = [JSON.stringify({ type: 'file-history-snapshot', cwd }), JSON.stringify({ type: 'user', cwd, message: { content: first } })]
	const file = path.join(PROJ, `${id}.jsonl`)
	fs.writeFileSync(file, `${lines.join('\n')}\n`)
	if (ageMs) {
		const t = new Date(Date.now() - ageMs)
		fs.utimesSync(file, t, t)
	}
}

beforeEach(() => {
	// Every folder, not only PROJ: some tests file transcripts under a directory's own.
	fs.rmSync(path.dirname(PROJ), { recursive: true, force: true })
	fs.mkdirSync(PROJ, { recursive: true })
})

test('a session with a process attached is never offered', () => {
	// The whole point of the list is that these are CLOSED. Offering a live one would put a
	// second window on a conversation somebody is in the middle of.
	const dir = project('orchard')
	transcript(A, dir)
	transcript(B, dir)
	assert.deepEqual(
		closedSessions([]).map((c) => c.id).sort(),
		[A, B],
		'both should be offered when nothing is running',
	)
	assert.deepEqual(
		closedSessions([A]).map((c) => c.id),
		[B],
		'a running session was offered as closed',
	)
})

test('a directory the machine would not start in is not offered', () => {
	// Reopening runs `claude` somewhere, so it is gated on the same allowlist as spawning.
	// A cwd read out of a file is still a cwd this process did not choose.
	transcript(A, '/etc')
	assert.deepEqual(closedSessions([]), [], 'offered a session outside the allowlist')
})

test('what it says about a session is read from the transcript', () => {
	// Not inferred. Matching a session to a directory by anything approximate is the
	// mistake this project has already made once, and the transcript states both outright.
	const dir = project('orchard')
	transcript(A, dir, 'why does the build take four minutes')
	const [one] = closedSessions([])
	assert.ok(one, 'nothing offered')
	assert.equal(one.cwd, dir)
	assert.equal(one.proj, 'orchard')
	assert.match(one.title, /four minutes/, 'the opening prompt is what tells two closed sessions apart')
})

test('the newest comes first and stale ones fall off', () => {
	const dir = project('orchard')
	transcript(A, dir, 'recent', 5 * 3600 * 1000)
	transcript(B, dir, 'ancient', 60 * 24 * 3600 * 1000)
	const ids = closedSessions([]).map((c) => c.id)
	assert.deepEqual(ids, [A], 'a two-month-old session is not one you are coming back to')
})

test('a transcript with no cwd is skipped rather than guessed at', () => {
	// Without a directory there is nowhere to reopen it, and picking one would be the
	// directory-matching bug wearing a different hat.
	fs.writeFileSync(path.join(PROJ, `${A}.jsonl`), `${JSON.stringify({ type: 'summary', summary: 'no cwd here' })}\n`)
	assert.deepEqual(closedSessions([]), [], 'offered a session with no directory')
})

test('a truncated transcript does not throw', () => {
	// The reader stops after a fixed number of bytes by design, so the last line it sees is
	// routinely half a JSON object. These files also reach 22MB, which is why it stops.
	const dir = project('orchard')
	fs.writeFileSync(path.join(PROJ, `${A}.jsonl`), `${JSON.stringify({ type: 'user', cwd: dir, message: { content: 'fine' } })}\n{"type":"user","mess`)
	const [one] = closedSessions([])
	assert.ok(one, 'a truncated tail lost the whole session')
	assert.equal(one.cwd, dir)
})

/** A transcript whose two ends name different directories, filed under `folderFor`'s folder.
 *  Claude Code names that folder after a directory, every non-alphanumeric made a dash. */
function twoEnded(from: string, to: string, folderFor: string, title = { early: false }) {
	const folder = path.join(HOME, '.claude', 'projects', folderFor.replace(/[^a-zA-Z0-9]/g, '-'))
	fs.mkdirSync(folder, { recursive: true })
	const filler = JSON.stringify({ type: 'assistant', cwd: from, message: { content: 'x'.repeat(1000) } })
	const named = JSON.stringify({ type: 'ai-title', aiTitle: 'TEST-ONLY boot loop', sessionId: A })
	const lines = [
		JSON.stringify({ type: 'user', cwd: from, message: { content: 'a pasted log nobody would recognize' } }),
		...(title.early ? [named] : []),
		// Past the 64KB head, so the two ends genuinely disagree.
		...Array.from({ length: 100 }, () => filler),
		...(title.early ? [] : [named]),
		JSON.stringify({ type: 'user', cwd: to, message: { content: 'carry on' } }),
	]
	fs.writeFileSync(path.join(folder, `${A}.jsonl`), `${lines.join('\n')}\n`)
	return folder
}

test('a session is reopened in the directory its transcript is filed under, whichever end names it', () => {
	// `claude --resume` finds a conversation through the current directory's folder. Measured
	// across 23 transcripts here: the tail's directory named another folder in 6, the head's
	// in 4 — so neither end alone can be trusted to reopen in the right place.
	const from = project('TEST-ONLY-started-here')
	const to = project('TEST-ONLY-ended-here')
	// Moved: a new file under the new folder, opening with the old history.
	const moved = twoEnded(from, to, to)
	let [one] = closedSessions([])
	assert.equal(one?.cwd, to, 'a moved session reopened where its transcript is not')
	assert.equal(one?.title, 'TEST-ONLY boot loop', 'listed by its opening prompt, not its title')
	fs.rmSync(moved, { recursive: true })
	// Wandered: started here, `cd`'d elsewhere, still filed under where it started.
	twoEnded(from, to, from)
	;[one] = closedSessions([])
	assert.equal(one?.cwd, from, 'a session that cd-ed away reopened where its transcript is not')
})

test('a title written early in a long session still names it', () => {
	const from = project('TEST-ONLY-started-here')
	twoEnded(from, from, from, { early: true })
	assert.equal(closedSessions([])[0]?.title, 'TEST-ONLY boot loop')
})

test('a session whose tab is still there says so, and one without a tab does not', () => {
	const dir = project('orchard')
	transcript(A, dir)
	transcript(B, dir)
	const seat = { host: 'cmux' as const, tab: 15, workspace: 'TEST-ONLY-ws', unread: false, surface: 'TEST-ONLY-pane', panes: [] }
	const got = closedSessions([], Date.now(), 12, (id) => (id === A ? seat : undefined))
	assert.equal(got.find((c) => c.id === A)?.tab, 15)
	assert.equal(got.find((c) => c.id === B)?.tab, undefined)
})

test('a session still in its tab is offered however many newer ones there are', () => {
	// The tab check ran on the newest twelve only, so a week-old session sitting in a tab
	// you can see in cmux was not offered at all.
	const dir = project('orchard')
	const ids = Array.from({ length: 14 }, (_, i) => `${String(i).padStart(8, '0')}-1111-2222-3333-444444444444`)
	ids.forEach((id, i) => transcript(id, dir, `session ${i}`, (i + 1) * 3600 * 1000))
	const oldest = ids[13]
	const seat = { host: 'cmux' as const, tab: 15, workspace: 'TEST-ONLY-ws', unread: false, surface: 'TEST-ONLY-pane', panes: [] }
	const got = closedSessions([], Date.now(), 12, (id) => (id === oldest ? seat : undefined))
	assert.equal(got[0]?.id, oldest, 'the one in its tab comes first')
	assert.equal(got[0]?.tab, 15)
	assert.equal(got.length, 13, 'twelve newest of the rest, plus it')
})

test('a new session goes into a project pane Claude used, and never a plain shell that may be yours', () => {
	const seat = (tab: number, panes: number) => ({ host: 'cmux' as const, tab, workspace: `TEST-ONLY-ws${tab}`, unread: false, surface: `TEST-ONLY-pane${tab}`, panes: Array.from({ length: panes }, () => ({ surface: 'x', title: 'x' })) })
	const dir = '/tmp/TEST-ONLY-project'
	// A split tab: Claude's old pane and a shell beside it. Claude's pane is the one.
	assert.equal(paneToStartIn(dir, [{ at: seat(3, 2), dir, idle: true, hadClaude: false }, { at: seat(4, 2), dir, idle: true, hadClaude: true }])?.tab, 4)
	// No Claude history, alone in its tab or beside others: a shell you may keep for yourself.
	assert.equal(paneToStartIn(dir, [{ at: seat(5, 1), dir, idle: true, hadClaude: false }]), undefined)
	assert.equal(paneToStartIn(dir, [{ at: seat(6, 2), dir, idle: true, hadClaude: false }]), undefined)
	// Busy, or another project: a new tab, as before.
	assert.equal(paneToStartIn(dir, [{ at: seat(7, 1), dir, idle: false, hadClaude: true }]), undefined)
	assert.equal(paneToStartIn(dir, [{ at: seat(8, 1), dir: '/tmp/TEST-ONLY-other', idle: true, hadClaude: true }]), undefined)
	// A pane whose directory is not known is never taken for this process's own cwd.
	assert.equal(paneToStartIn(process.cwd(), [{ at: seat(9, 1), dir: '', idle: true, hadClaude: true }]), undefined)
})

test('a closed session is resumed in its tab only while that very pane is a bare shell', () => {
	const at = { host: 'cmux' as const, tab: 2, workspace: 'TEST-ONLY-ws', unread: false, surface: 'TEST-ONLY-pane', panes: [] }
	const other = { ...at, surface: 'TEST-ONLY-other-pane' }
	const snaps = (shells: { at: typeof at; idle: boolean }[]) => [
		{ host: {} as never, snap: { seats: new Map([[A, at]]), byPid: new Map(), byTty: new Map(), shells: shells.map((s) => ({ ...s, dir: '/x', hadClaude: true })) } },
	]
	assert.equal(resumableSeat(A, snaps([{ at, idle: true }]))?.tab, 2)
	assert.equal(resumableSeat(A, snaps([{ at, idle: false }])), undefined, 'typed into a pane that is running something')
	// Another pane of the same tab being idle says nothing about the session's own.
	assert.equal(resumableSeat(A, snaps([{ at: other, idle: true }])), undefined)
	assert.equal(resumableSeat(B, snaps([{ at, idle: true }])), undefined, 'a session with no tab')
})
