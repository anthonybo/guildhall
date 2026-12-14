import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { START_SLACK_MS, isLive, liveQwen, parseEntry, type QwenEntry } from './registry.ts'

/** A fake ~/.qwen with the given registry files. */
function home(files: Record<string, unknown>) {
	const at = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-qwen-'))
	fs.mkdirSync(path.join(at, 'sessions'))
	for (const [name, body] of Object.entries(files)) fs.writeFileSync(path.join(at, 'sessions', name), typeof body === 'string' ? body : JSON.stringify(body))
	return at
}

const entry = (pid: number, id: string, extra: Record<string, unknown> = {}) => ({
	schemaVersion: 1,
	pid,
	procStart: null,
	sessionId: id,
	cwd: 'C:\\work\\example',
	name: 'example-1',
	startedAt: 1_000_000,
	qwenVersion: '0.30.0',
	kind: 'tui',
	...extra,
})

const T0 = 1_000_000
const all = { alive: () => true, started: () => T0 - 1000 }

test('a registry file is read into an entry, keeping kind and cwd', () => {
	const e = parseEntry(JSON.stringify(entry(7, 'a1', { kind: 'serve' })))
	assert.deepEqual(e, { pid: 7, sessionId: 'a1', cwd: 'C:\\work\\example', name: 'example-1', startedAt: T0, kind: 'serve', qwenVersion: '0.30.0' })
})

test('a file without a usable pid or session id is not an entry', () => {
	assert.equal(parseEntry('{nope'), null)
	assert.equal(parseEntry(JSON.stringify(entry(0, 'a1'))), null)
	assert.equal(parseEntry(JSON.stringify(entry(-3, 'a1'))), null)
	assert.equal(parseEntry(JSON.stringify(entry(7.5, 'a1'))), null)
	assert.equal(parseEntry(JSON.stringify(entry(7, ''))), null)
	assert.equal(parseEntry(JSON.stringify({ ...entry(7, 'a1'), sessionId: 42 })), null)
})

test('a file whose process has exited is not a live session, though the file is still there', () => {
	const at = home({ '11.json': entry(11, 'gone'), '12-abc123.json': entry(12, 'here') })
	const live = liveQwen(at, { alive: (pid) => pid === 12, started: () => T0 - 1000 })
	assert.deepEqual(
		live.map((e) => e.sessionId),
		['here'],
	)
})

test('a recycled pid, a process that started after the session did, is not that session', () => {
	const e = parseEntry(JSON.stringify(entry(9, 'old'))) as QwenEntry
	assert.equal(isLive(e, { alive: () => true, started: () => T0 + START_SLACK_MS + 1 }), false)
})

test('a resumed session whose process started long before it is still live', () => {
	// The mistake recorded in MISTAKES.md: closeness of the two stamps is the wrong test.
	const e = parseEntry(JSON.stringify(entry(9, 'resumed'))) as QwenEntry
	assert.equal(isLive(e, { alive: () => true, started: () => T0 - 6 * 60 * 60_000 }), true)
})

test('a process that reads as starting a moment after its own session is still that session', () => {
	const e = parseEntry(JSON.stringify(entry(9, 'rounded'))) as QwenEntry
	assert.equal(isLive(e, { alive: () => true, started: () => T0 + 999 }), true)
})

test('a start time not known yet keeps the session, and a pid the process table lacks drops it', () => {
	const e = parseEntry(JSON.stringify(entry(9, 'x'))) as QwenEntry
	assert.equal(isLive(e, { alive: () => true, started: () => undefined }), true)
	assert.equal(isLive(e, { alive: () => true, started: () => null }), false)
})

test('one session in two files is listed once, from the newer process, and says it has two holders', () => {
	const at = home({
		'21.json': entry(21, 'same', { startedAt: T0 - 5000 }),
		'22-ff.json': entry(22, 'same', { startedAt: T0 }),
	})
	const live = liveQwen(at, all)
	assert.equal(live.length, 1)
	assert.equal(live[0]!.pid, 22)
	assert.equal(live[0]!.holders, 2)
})

test('open in a terminal and the Web Shell at once, the row is the terminal one', () => {
	// The terminal has the pane to read and type into; the Web Shell has none.
	const at = home({
		'21.json': entry(21, 'same', { startedAt: T0 - 5000, kind: 'tui' }),
		'22-ff.json': entry(22, 'same', { startedAt: T0, kind: 'serve' }),
	})
	const [e] = liveQwen(at, all)
	assert.deepEqual([e!.pid, e!.kind, e!.holders], [21, 'tui', 2])
	assert.equal(liveQwen(home({ '31.json': entry(31, 'one') }), all)[0]!.holders, 1)
})

test('files that are not registry entries are ignored, and a missing directory is no sessions', () => {
	const at = home({ 'notes.txt': 'x', 'abc.json': entry(5, 'n'), '31.json': entry(31, 'ok') })
	assert.deepEqual(
		liveQwen(at, all).map((e) => e.sessionId),
		['ok'],
	)
	assert.deepEqual(liveQwen(path.join(at, 'nowhere'), all), [])
})
