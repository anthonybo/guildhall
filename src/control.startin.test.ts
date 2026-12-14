/**
 * Typing a session's start into a tab that is already there — only when that pane is
 * really the one answering, and only names that cannot break out of their quotes.
 *
 * A fake cmux records every call and answers as whichever pane a file names, so nothing
 * here can reach a real terminal.
 */
import assert from 'node:assert/strict'
import test, { beforeEach } from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-startin-'))
const log = path.join(dir, 'calls')
const answers = path.join(dir, 'answers-as')
const fake = path.join(dir, 'cmux')
// Appends its arguments, one call per line, and answers as the pane named in `answers`.
fs.writeFileSync(fake, `#!/bin/sh\nprintf '%s\\n' "$*" >> '${log}'\nprintf '{"surface_id":"%s"}\\n' "$(cat '${answers}')"\n`, { mode: 0o755 })
process.env.GUILDHALL_CMUX = fake
process.env.GUILDHALL_CMUX_TIMEOUT = '60000'
process.env.GUILDHALL_CONFIG_DIR = dir
const ROOT = path.join(dir, 'projects')
process.env.GUILDHALL_PROJECTS = ROOT
const project = path.join(ROOT, 'TEST-ONLY-project')
fs.mkdirSync(path.join(project, '.git'), { recursive: true })

const { startIn, typable } = await import('./control.ts')
const { cmux } = await import('./terminal/cmux/index.ts')
// Whether the pane is a bare shell right now, as the host would answer; real cmux asks `ps`
// about a tty, which a test has none of. Each test says which answer it gets.
let idle = true
const asked: unknown[] = []
cmux.idleNow = async (pane) => (asked.push(pane), idle)

const WS = '00000000-0000-4000-8000-000000000000'
const PANE = '11111111-0000-4000-8000-000000000000'
const ID = '22222222-0000-4000-8000-000000000000'
const calls = () => (fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n') : [])

/** The fake cmux is a sh script, and cmux is Mac-only: the tests that need it to answer. */
const MAC_ONLY = { skip: process.platform === 'win32' && 'cmux does not exist on Windows; the stand-in is a sh script' }

beforeEach(() => {
	fs.rmSync(log, { force: true })
	idle = true
	asked.length = 0
})

test('a pane that was idle in the snapshot but is busy now gets nothing typed, so a new tab opens', MAC_ONLY, async () => {
	// The snapshot that chose this pane may be seconds old; vim opened since must not get
	// `cd … && claude …` as keystrokes. typed:false is what makes the caller spawn instead.
	fs.writeFileSync(answers, PANE)
	idle = false
	const r = await startIn({ workspace: WS, surface: PANE }, project, ID, true)
	assert.deepEqual(r, { ok: false, error: 'that pane is busy now', typed: false })
	assert.deepEqual(asked, [{ host: 'cmux', workspace: WS, surface: PANE }], 'asked about exactly this pane')
	assert.ok(!calls().some((c) => c.includes('terminal.input')), `typed into a busy pane: ${calls().join(' | ')}`)
})

// Skipped on Windows too: there it passed only because the stand-in could not start at all.
test('a pane that is not the one answering gets nothing typed, and says so', MAC_ONLY, async () => {
	// What a stale pane id looks like: cmux falls back to the focused pane, which answers.
	fs.writeFileSync(answers, '99999999-0000-4000-8000-000000000000')
	const r = await startIn({ workspace: WS, surface: PANE }, project, ID, true)
	assert.equal(r.ok, false)
	assert.equal(r.typed, false, 'reported as typed, so the caller would not fall back to a new tab')
	assert.ok(!calls().some((c) => c.includes('terminal.input')), `typed into the wrong pane: ${calls().join(' | ')}`)
})

test('the right pane gets one line, cleared first, naming the conversation', MAC_ONLY, async () => {
	fs.writeFileSync(answers, PANE)
	const r = await startIn({ workspace: WS, surface: PANE }, project, ID, true)
	assert.equal(r.ok, true)
	assert.equal(r.typed, true)
	const input = calls().filter((c) => c.includes('terminal.input'))
	assert.equal(input.length, 1)
	// ^E^U, as JSON escapes them, before the command.
	assert.ok(input[0].includes(String.raw`"\u0005\u0015cd '`), input[0])
	assert.ok(input[0].includes(`claude --resume ${ID}`), input[0])
})

test('a directory name that could escape its quotes is not typed', () => {
	assert.equal(typable('/Users/x/projects/app'), true)
	assert.equal(typable("/Users/x/Anthony's app"), false)
	// DEL is a backspace to a line editor: it could erase the opening quote.
	assert.equal(typable('/Users/x/a\u007f$(touch TEST-ONLY) #'), false)
	assert.equal(typable('/Users/x/a\u009bb'), false)
	assert.equal(typable('/Users/x/a\nb'), false)
})
