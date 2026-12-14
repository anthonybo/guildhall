import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { DEFAULT_WINDOW, Screens, qwenRows, stateOf, windowOf } from './rows.ts'
import { emptyDigest, resetQwenTranscripts } from './transcript.ts'
import { DONE_WINDOW, ZOMBIE_WINDOW } from '../../data/score.ts'
import type { Seat } from '../../terminal/index.ts'
import type { QwenEntry } from './registry.ts'

const NOW = 2_000_000_000_000
const seat: Seat = { host: 'herdr', tab: 1, workspace: 'w1', unread: false, surface: 'w1:p6', panes: [] }

const sig = (over: Partial<Parameters<typeof stateOf>[0]> = {}) => ({ d: emptyDigest(), waiting: false, now: NOW, stale: 1000, ...over })
const pendingDigest = () => {
	const d = emptyDigest()
	d.pending.set('c1', 'run_shell_command')
	return d
}

test('a dialog on screen is needs-you, whatever the transcript says', () => {
	assert.equal(stateOf(sig({ d: pendingDigest(), waiting: true })), 'needs')
	assert.equal(stateOf(sig({ status: 'blocked' })), 'needs')
})

test('a failed turn is an error', () => {
	const d = emptyDigest()
	d.failed = true
	assert.equal(stateOf(sig({ d })), 'error')
})

test("the host's own verdict is used when it has one", () => {
	assert.equal(stateOf(sig({ status: 'working' })), 'working')
	assert.equal(stateOf(sig({ status: 'done' })), 'review')
	assert.equal(stateOf(sig({ d: pendingDigest(), status: 'idle' })), 'done')
})

test('an open request or a pending call is working while the file is moving', () => {
	const d = emptyDigest()
	d.open.add('e1')
	assert.equal(stateOf(sig({ d })), 'working')
	assert.equal(stateOf(sig({ d: pendingDigest() })), 'working')
})

test('a session killed mid-turn is not working forever', () => {
	assert.equal(stateOf(sig({ d: pendingDigest(), stale: ZOMBIE_WINDOW + 1 })), 'parked')
})

test('nothing in flight is done for a while, then parked', () => {
	assert.equal(stateOf(sig({ stale: DONE_WINDOW - 1 })), 'done')
	assert.equal(stateOf(sig({ stale: DONE_WINDOW + 1 })), 'parked')
})

test('the screen is read only for a seated session with a call pending, at most once per gap', async () => {
	let reads = 0
	const s = new Screens(async () => {
		reads++
		return 'Allow execution of: ls?\n● 1. Yes, allow once'
	}, 2000)
	assert.equal(s.waiting('a', undefined, true, 0), false)
	assert.equal(s.waiting('a', seat, false, 0), false)
	assert.equal(reads, 0)
	assert.equal(s.waiting('a', seat, true, 0), false) // asked now, answered for the next poll
	await new Promise((r) => setImmediate(r))
	assert.equal(reads, 1)
	assert.equal(s.waiting('a', seat, true, 1000), true)
	assert.equal(reads, 1)
	s.waiting('a', seat, true, 2000)
	await new Promise((r) => setImmediate(r))
	assert.equal(reads, 2)
})

test('once nothing is pending the old verdict is dropped, so a stale dialog is not shown', async () => {
	const s = new Screens(async () => 'Do you want to proceed?\nyes, allow once', 0)
	s.waiting('a', seat, true, 0)
	await new Promise((r) => setImmediate(r))
	assert.equal(s.waiting('a', seat, true, 1), true)
	assert.equal(s.waiting('a', seat, false, 2), false)
	assert.equal(s.waiting('a', seat, true, 3), false)
})

test('a screen that could not be read changes nothing', async () => {
	const s = new Screens(async () => null, 0)
	s.waiting('a', seat, true, 0)
	await new Promise((r) => setImmediate(r))
	assert.equal(s.waiting('a', seat, true, 1), false)
})

function home(settings?: unknown) {
	const at = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-qwen-r-'))
	if (settings) fs.writeFileSync(path.join(at, 'settings.json'), JSON.stringify(settings))
	return at
}

test("the context window is the configured model's, from Qwen Code's settings", () => {
	const at = home({ model: { name: 'local-a' }, modelProviders: { openai: [{ id: 'other', generationConfig: { contextWindowSize: 5 } }, { id: 'local-a', generationConfig: { contextWindowSize: 65536 } }] } })
	assert.equal(windowOf(at, 0), 65536)
	assert.equal(windowOf(home(), 0), DEFAULT_WINDOW)
})

// The platform's own path, because the project name is its last component by the platform's
// rules: a Windows path on a Mac is one long name and the row read 'C:\work\example'.
const entry = (id: string, extra: Partial<QwenEntry> = {}): QwenEntry => ({ pid: 1, sessionId: id, cwd: path.join(path.sep, 'work', 'example'), startedAt: NOW - 5000, kind: 'tui', ...extra })

test('a row per live session, marked as Qwen and titled from its transcript', () => {
	resetQwenTranscripts()
	const at = home()
	const chats = path.join(at, 'projects', 'p', 'chats')
	fs.mkdirSync(chats, { recursive: true })
	fs.writeFileSync(path.join(chats, 's1.jsonl'), JSON.stringify({ type: 'user', provenance: 'real_user', timestamp: new Date(NOW - 1000).toISOString(), message: { parts: [{ text: 'hi' }] } }) + '\n')
	fs.writeFileSync(path.join(chats, 's1.title.json'), JSON.stringify({ displayName: 'Say hello' }))
	const { rows, deal } = qwenRows({ now: NOW, snaps: [], tabs: new Map([['s1', seat]]) }, { home: at, live: () => [entry('s1')], screens: new Screens(async () => null) })
	assert.equal(rows.length, 1)
	const r = rows[0]!
	assert.deepEqual({ id: r.id, agent: r.agent, proj: r.proj, title: r.title, turns: r.turns, state: r.state, stale: r.stale }, { id: 's1', agent: 'qwen', proj: 'example', title: 'Say hello', turns: 1, state: 'done', stale: 1000 })
	assert.deepEqual(deal, ['s1'])
})

test('a conversation open in two places says so, whatever it is doing', () => {
	resetQwenTranscripts()
	const { rows } = qwenRows({ now: NOW, snaps: [], tabs: new Map() }, { home: home(), live: () => [entry('t', { holders: 2 })], screens: new Screens(async () => null) })
	assert.match(rows[0]!.doing, /open in two places/)
	assert.equal(rows[0]!.short, 'open twice')
	const one = qwenRows({ now: NOW, snaps: [], tabs: new Map() }, { home: home(), live: () => [entry('t', { holders: 1 })], screens: new Screens(async () => null) })
	assert.doesNotMatch(one.rows[0]!.doing, /two places/)
})

test("the Qwen4 app's Web Shell session is shown, says where it is, and its screen is never read", () => {
	resetQwenTranscripts()
	const at = home()
	const chats = path.join(at, 'projects', 'p', 'chats')
	fs.mkdirSync(chats, { recursive: true })
	// A call with no result yet: exactly when a terminal session's screen would be read.
	const pending = { type: 'assistant', timestamp: new Date(NOW - 1000).toISOString(), message: { parts: [{ functionCall: { id: 'c1', name: 'run_shell_command', args: {} } }] } }
	fs.writeFileSync(path.join(chats, 'w.jsonl'), JSON.stringify(pending) + '\n')
	let reads = 0
	const { rows } = qwenRows({ now: NOW, snaps: [], tabs: new Map([['w', seat]]) }, { home: at, live: () => [entry('w', { kind: 'serve' })], screens: new Screens(async () => (reads++, '')) })
	assert.equal(rows[0]!.state, 'working')
	assert.equal(reads, 0)
	const idle = qwenRows({ now: NOW, snaps: [], tabs: new Map() }, { home: at, live: () => [entry('w', { kind: 'serve', startedAt: NOW - 5000 })], screens: new Screens(async () => null) })
	assert.equal(idle.rows[0]!.doing, 'running run_shell_command')
	// With nothing in flight it says where to go to answer it, since it has no terminal.
	const quiet = qwenRows({ now: NOW, snaps: [], tabs: new Map() }, { home: at, live: () => [entry('none', { kind: 'serve' })], screens: new Screens(async () => null) })
	assert.equal(quiet.rows[0]!.doing, 'in the Qwen4 app')
})

/** A home-folder session's transcript (and title file, when given), for the naming tests. */
function homeSession(id: string, title?: { displayName: string; source: string } | string, writes: string[] = []) {
	const at = home()
	const chats = path.join(at, 'projects', 'p', 'chats')
	fs.mkdirSync(chats, { recursive: true })
	const me = os.homedir()
	const recs = [
		{ type: 'user', provenance: 'real_user', timestamp: new Date(NOW - 2000).toISOString(), cwd: me, message: { parts: [{ text: 'Hello we started creating this project but it is slow' }] } },
		...writes.map((w, i) => ({ type: 'assistant', timestamp: new Date(NOW - 1000).toISOString(), cwd: me, message: { parts: [{ functionCall: { id: 'w' + i, name: 'write_file', args: { file_path: path.join(me, w, 'main.py') } } }] } })),
		...writes.map((_, i) => ({ type: 'tool_result', timestamp: new Date(NOW - 900).toISOString(), toolCallResult: { callId: 'w' + i, status: 'success' } })),
	]
	fs.writeFileSync(path.join(chats, id + '.jsonl'), recs.map((r) => JSON.stringify(r)).join('\n') + '\n')
	if (title !== undefined) fs.writeFileSync(path.join(chats, id + '.title.json'), typeof title === 'string' ? title : JSON.stringify(title))
	return qwenRows({ now: NOW, snaps: [], tabs: new Map() }, { home: at, live: () => [entry(id, { cwd: me })], screens: new Screens(async () => null) }).rows[0]!
}

test('a name chosen in Qwen Code (/rename) is what the row is called, before anything else', () => {
	resetQwenTranscripts()
	const r = homeSession('n1', { displayName: 'Poe memory bot', source: 'user' }, ['poe2-memory-bot'])
	assert.deepEqual([r.name, r.proj, r.title], ['Poe memory bot', 'Poe memory bot', 'Poe memory bot'])
})

test('without a chosen name, a home-folder session is named for the folder its writes went to', () => {
	resetQwenTranscripts()
	const r = homeSession('n2', { displayName: 'Hello we started creating this project but it is slow', source: 'prompt' }, ['poe2-memory-bot', 'poe2-memory-bot'])
	assert.deepEqual([r.name, r.proj], ['poe2-memory-bot', 'poe2-memory-bot'])
	assert.match(r.title, /^Hello we started/, 'the opening line is still the long title')
})

test('with neither, it falls back to a short opening line', () => {
	resetQwenTranscripts()
	const r = homeSession('n3', { displayName: 'Hello we started creating this project but it is slow', source: 'prompt' })
	assert.match(r.proj, /^Hello we started creating…$/)
})

test('a missing or unreadable title file falls back cleanly to the work folder', () => {
	resetQwenTranscripts()
	assert.equal(homeSession('n4', undefined, ['site']).proj, 'site')
	resetQwenTranscripts()
	assert.equal(homeSession('n5', '{broken', ['site']).proj, 'site')
})

test('a session in a project folder keeps the folder as its project, and a chosen name as its name', () => {
	resetQwenTranscripts()
	const at = home()
	const chats = path.join(at, 'projects', 'p', 'chats')
	fs.mkdirSync(chats, { recursive: true })
	fs.writeFileSync(path.join(chats, 'n6.jsonl'), '')
	fs.writeFileSync(path.join(chats, 'n6.title.json'), JSON.stringify({ displayName: 'Tidy the parser', source: 'manual' }))
	const r = qwenRows({ now: NOW, snaps: [], tabs: new Map() }, { home: at, live: () => [entry('n6')], screens: new Screens(async () => null) }).rows[0]!
	assert.deepEqual([r.proj, r.name], ['example', 'Tidy the parser'])
})

test('a resumed session is not working on a call its killed predecessor never finished', () => {
	resetQwenTranscripts()
	const at = home()
	const chats = path.join(at, 'projects', 'p', 'chats')
	fs.mkdirSync(chats, { recursive: true })
	const before = { type: 'assistant', timestamp: new Date(NOW - 30 * 60_000).toISOString(), message: { parts: [{ functionCall: { id: 'dead', name: 'run_shell_command', args: { command: 'app.exe &' } } }] } }
	fs.writeFileSync(path.join(chats, 'r1.jsonl'), JSON.stringify(before) + '\n')
	const resumed = qwenRows({ now: NOW, snaps: [], tabs: new Map() }, { home: at, live: () => [entry('r1', { startedAt: NOW - 60_000 })], screens: new Screens(async () => null) })
	assert.notEqual(resumed.rows[0]!.state, 'working')
	assert.doesNotMatch(resumed.rows[0]!.doing, /running/)
	// The process that made it, still alive, is working on it.
	const same = qwenRows({ now: NOW, snaps: [], tabs: new Map() }, { home: at, live: () => [entry('r1', { startedAt: NOW - 40 * 60_000 })], screens: new Screens(async () => null) })
	assert.equal(same.rows[0]!.state, 'working')
})
