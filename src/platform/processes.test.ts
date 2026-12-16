/**
 * Each process question, asked of a Mac and of Windows through injected runners.
 *
 * The darwin cases pin that the commands and flags are the ones guildhall always ran —
 * the move into this layer was meant to change nothing there. The win32 cases are
 * fixture-only (see fixtures.ts).
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import type { Run } from './run.ts'
import { commandLines, commandOf, cwdOf, describe, idleTtys, openFiles, parentOf, portListener, startTimes, ttyOf } from './processes.ts'
import { LEAD, NETSTAT, RESUMED, T0, TASKLIST_NODE, fakeWin } from './fixtures.ts'

/** A runner answering by command line, recording what it was asked. */
function runner(answers: Record<string, string | Error>) {
	const asked: string[] = []
	const run: Run = (cmd, args) => {
		const key = [cmd, ...args].join(' ')
		asked.push(key)
		const a = answers[key]
		if (a === undefined) throw new Error(`unexpected: ${key}`)
		if (a instanceof Error) throw a
		return a
	}
	return { run, asked }
}

const mac = (answers: Record<string, string | Error>) => {
	const r = runner(answers)
	return { ...r, deps: { os: 'darwin' as const, run: r.run } }
}

test('darwin: start times from ps lstart, parsed as local time; a missing pid is gone', () => {
	const m = mac({ 'ps -o pid=,lstart= -p 101,102': '  101 Mon Dec  7 15:52:01 2026\n' })
	const got = startTimes([101, 102], m.deps)!
	assert.equal(got.get(101), new Date(2026, 11, 7, 15, 52, 1).getTime())
	assert.equal(got.has(102), false)
})

test('darwin: ps failing outright means none of them exist', () => {
	assert.deepEqual(startTimes([7], mac({ 'ps -o pid=,lstart= -p 7': new Error('exit 1') }).deps), new Map())
})

test('win32: start times are not guessed at', () => {
	// The registry's procStart format on Windows is unverified; see startTimes.
	assert.equal(startTimes([2000], { os: 'win32', run: runner({}).run, win: fakeWin().win }), undefined)
})

test('darwin: describe reads tty, start and program from one ps', () => {
	const m = mac({ 'ps -o tty=,lstart=,args= -p 55': 'ttys9  Fri Oct 30 16:30:10 2026     /Users/x/.local/bin/claude --resume abc\n' })
	const d = describe(55, 0, m.deps)!
	assert.equal(d.tty, 'ttys9')
	assert.equal(d.program, 'claude')
	assert.equal(d.args, ' --resume abc')
	assert.equal(d.started, new Date(2026, 9, 30, 16, 30, 10).getTime())
	assert.equal(describe(56, 0, mac({ 'ps -o tty=,lstart=,args= -p 56': '' }).deps), null)
})

test('win32: describe is unknown until the snapshot lands, then has no tty', () => {
	const f = fakeWin()
	const deps = { os: 'win32' as const, run: runner({}).run, win: f.win }
	assert.equal(describe(2000, T0, deps), undefined)
	f.answer()
	assert.deepEqual(describe(2000, T0, deps), { started: T0 - 60_000, program: 'claude', args: `--resume ${RESUMED}` })
	assert.equal(describe(31337, T0, deps), null, 'a pid absent from a fresh table is gone')
})

test('cwd: lsof on darwin, nothing on Windows', () => {
	const m = mac({ '/usr/sbin/lsof -a -p 55 -d cwd -Fn': 'p55\nfcwd\nn/Users/x/projects/room\n' })
	assert.equal(cwdOf(55, m.deps), '/Users/x/projects/room')
	assert.equal(cwdOf(55, { os: 'linux', run: runner({ 'lsof -a -p 55 -d cwd -Fn': 'n/home/x\n' }).run }), '/home/x', 'linux finds lsof on PATH')
	assert.equal(cwdOf(55, { os: 'win32', run: runner({}).run }), undefined)
})

test('command lines: ps -Ao on darwin, the snapshot on Windows', () => {
	const m = mac({ 'ps -Ao pid=,command=': '    1 /sbin/launchd\n  300 /x/claude --parent-session-id p\n' })
	assert.equal(commandLines(0, m.deps)!.get(300), '/x/claude --parent-session-id p')
	const f = fakeWin()
	const deps = { os: 'win32' as const, run: runner({}).run, win: f.win }
	assert.equal(commandLines(T0, deps), undefined, 'an unlisted table read as "no processes"')
	f.answer()
	assert.match(commandLines(T0, deps)!.get(2100)!, new RegExp(`--parent-session-id ${LEAD}`))
})

test('idle ttys: only shells in the foreground on darwin; none on Windows', () => {
	const m = mac({ 'ps -axo tty=,stat=,comm=': 'ttys1 Ss+ -zsh\nttys2 S+ -zsh\nttys2 S+ vim\n?? Ss launchd\n' })
	assert.deepEqual([...idleTtys(m.deps)], ['ttys1'])
	assert.deepEqual([...idleTtys({ os: 'win32', run: runner({}).run })], [])
})

test('parent: /bin/ps twice on darwin, and launchd is nobody', () => {
	const m = mac({ '/bin/ps -o ppid= -p 1200': '  1100\n', '/bin/ps -o command= -p 1100': 'node tools/serve.mjs\n' })
	assert.deepEqual(parentOf(1200, m.deps), { pid: 1100, command: 'node tools/serve.mjs' })
	assert.equal(parentOf(9, mac({ '/bin/ps -o ppid= -p 9': '1\n' }).deps), null)
})

test('parent: one blocking snapshot on Windows', () => {
	const f = fakeWin()
	const p = parentOf(1200, { os: 'win32', run: runner({}).run, win: f.win })
	assert.equal(p?.pid, 1100)
	assert.match(p!.command, /tools\\serve\.mjs/)
	assert.deepEqual(f.calls, ['sync powershell.exe'], 'a button press must not wait a poll for its answer')
	assert.equal(commandOf('900', { os: 'win32', run: runner({}).run, win: f.win }).includes('main.mjs'), true)
})

test('Windows: the port holder asked about on every retry costs one snapshot, not one each time', () => {
	// A room open while the service holds the port asks who holds it on each retry; each
	// blocking snapshot is a PowerShell start on the event loop (review finding).
	const f = fakeWin()
	const deps = { os: 'win32' as const, run: runner({}).run, win: f.win }
	for (let i = 0; i < 3; i++) assert.match(commandOf('1100', deps), /tools\\serve\.mjs/)
	assert.deepEqual(f.calls, ['sync powershell.exe'])
})

test('port listener: lsof on darwin; netstat then tasklist on Windows', () => {
	const m = mac({ '/usr/sbin/lsof -nP -iTCP:4319 -sTCP:LISTEN -F pc': 'p900\ncnode\n' })
	assert.deepEqual(portListener(4319, m.deps), { pid: '900', cmd: 'node' })
	const w = runner({ 'netstat -ano': NETSTAT, 'tasklist /fi PID eq 900 /fo csv /nh': TASKLIST_NODE })
	assert.deepEqual(portListener(4319, { os: 'win32', run: w.run }), { pid: '900', cmd: 'node.exe' })
	assert.equal(portListener(5555, { os: 'win32', run: w.run }), null)
	assert.deepEqual(w.asked, ['netstat -ano', 'tasklist /fi PID eq 900 /fo csv /nh', 'netstat -ano'], 'tasklist ran for a port nobody holds')
})

test('open files: lsof finding nothing is an answer; Windows cannot ask', () => {
	const nothing = Object.assign(new Error('exit 1'), { stdout: '' })
	assert.equal(openFiles('codex', mac({ '/usr/sbin/lsof -c codex -Fn': nothing }).deps), '')
	assert.equal(openFiles('codex', mac({ '/usr/sbin/lsof -c codex -Fn': new Error('ENOENT') }).deps), null)
	assert.equal(openFiles('codex', { os: 'win32', run: runner({}).run }), null)
})

test('tty: ps on darwin, none on Windows, where ps is not asked at all', () => {
	const m = mac({ 'ps -o tty= -p 55': 'TEST-ONLY-tty\n' })
	assert.equal(ttyOf(55, m.deps), 'TEST-ONLY-tty')
	const win = runner({})
	assert.equal(ttyOf(55, { os: 'win32', run: win.run }), '')
	assert.deepEqual(win.asked, [], "Git Bash's ps refuses -o and prints it into the log")
})
