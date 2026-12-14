/**
 * The Windows process table, exercised on a Mac with output shaped like the real thing.
 * See fixtures.ts for what that does and does not prove.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import { MIN_GAP, SNAPSHOT_SCRIPT, parseNetstat, parseSnapshot, parseTasklist, programOf } from './winprocs.ts'
import { psArgs } from './run.ts'
import { NETSTAT, SNAPSHOT, T0, TASKLIST_NODE, TASKLIST_NONE, fakeWin } from './fixtures.ts'

test('a snapshot line becomes a process, and a protected one keeps its name', () => {
	const t = parseSnapshot(SNAPSHOT)
	assert.equal(t.has(0), false, 'pid 0 is not a process anyone can ask about')
	assert.deepEqual(t.get(900), { pid: 900, ppid: 800, started: T0 - 6e6, name: 'node.exe', command: '"C:\\Program Files\\nodejs\\node.exe" C:\\src\\guildhall\\dist\\main.mjs --headless' })
	// No command line (another user's process): still answers "who is this" by name.
	assert.equal(t.get(2200)?.name, 'svchost.exe')
	assert.equal(t.get(2200)?.command, '')
})

test('the program is the same word ps would give, quoted or not', () => {
	assert.deepEqual(programOf('"C:\\Users\\me\\.local\\bin\\claude.exe" --resume x'), { program: 'claude', args: '--resume x' })
	assert.deepEqual(programOf('C:\\Users\\me\\.local\\bin\\claude.exe --resume x'), { program: 'claude', args: '--resume x' })
	assert.equal(programOf('"C:\\Program Files\\nodejs\\node.exe" cli.js').program, 'node', 'a space inside quotes split the path')
	assert.equal(programOf('').program, '')
})

test('the listener is found by its foreign address, in either family', () => {
	assert.equal(parseNetstat(NETSTAT, 4319), 900, 'missed a dual-stack [::] listener, which is what node binds')
	assert.equal(parseNetstat(NETSTAT, 135), 1300)
	// a client connection TO the port and an established row FROM it are not listeners
	assert.equal(parseNetstat(NETSTAT, 43190), null)
	assert.equal(parseNetstat('', 4319), null)
})

test('a German netstat still finds the listener', () => {
	// The state column is localised; matching the word LISTENING would find nothing here.
	const de = '  TCP    0.0.0.0:4319           0.0.0.0:0              ABHÖREN         4242\r\n'
	assert.equal(parseNetstat(de, 4319), 4242)
})

test('tasklist names the pid asked about, and its INFO line names nothing', () => {
	assert.equal(parseTasklist(TASKLIST_NODE, 900), 'node.exe')
	assert.equal(parseTasklist(TASKLIST_NODE, 90), null, 'matched a pid by prefix')
	assert.equal(parseTasklist(TASKLIST_NONE, 900), null)
})

test('the script reaches PowerShell intact, as UTF-16LE base64', () => {
	const args = psArgs(SNAPSHOT_SCRIPT)
	assert.equal(args[args.length - 2], '-EncodedCommand')
	assert.equal(Buffer.from(args[args.length - 1], 'base64').toString('utf16le'), SNAPSHOT_SCRIPT)
})

test('the poll path never blocks: unknown first, the table once it lands', () => {
	const f = fakeWin()
	assert.equal(f.win.latest(T0), undefined, 'claimed an answer before any snapshot existed')
	assert.deepEqual(f.calls, ['async powershell.exe'])
	// asking again while one is in flight starts nothing new
	assert.equal(f.win.latest(T0), undefined)
	assert.equal(f.calls.length, 1)
	f.answer()
	assert.equal(f.win.latest(T0)?.get(2000)?.name, 'claude.exe')
})

test('a table older than the question does not answer it', () => {
	const f = fakeWin()
	f.win.latest(T0)
	f.answer()
	// A process that started after the snapshot cannot be in it, so it must not be
	// reported as gone — that would write a starting session off for good.
	assert.equal(f.win.latest(T0 + 1), undefined)
})

test('PowerShell is started at most once per MIN_GAP, however often it is asked', () => {
	const f = fakeWin()
	f.win.latest(T0)
	f.answer(new Error('powershell failed'))
	f.tick(2000)
	f.win.latest(T0 + 2000)
	assert.equal(f.calls.length, 1, 'retried a failed snapshot two seconds later')
	f.tick(MIN_GAP)
	f.win.latest(T0 + 2000)
	assert.equal(f.calls.length, 2)
})

test('the blocking form is for buttons and answers at once', () => {
	const f = fakeWin()
	assert.equal(f.win.now()?.get(700)?.name, 'wscript.exe')
	assert.deepEqual(f.calls, ['sync powershell.exe'])
	// and it serves the poll path too
	assert.ok(f.win.latest(T0))
})
