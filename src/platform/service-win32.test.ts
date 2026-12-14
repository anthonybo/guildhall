/**
 * The Windows login service, driven on a Mac with a fixture process table.
 *
 * Proven here: the launcher's text, which processes count as ours, and the order they are
 * killed in. NOT proven: that wscript runs this file at logon, that cmd parses the quoting
 * as intended, or that killing the tree releases the port — those need a Windows machine.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { launcher, serviceProcs, unsafePath, windowsService } from './service-win32.ts'
import { parseSnapshot } from './winprocs.ts'
import { SNAPSHOT, VBS } from './fixtures.ts'

const table = parseSnapshot(SNAPSHOT)

test('the launcher runs node hidden, waits, and stops once its file is gone', () => {
	const v = launcher('C:\\Program Files\\nodejs\\node.exe', 'C:\\src\\g\\dist\\main.mjs', 'C:\\logs\\g.log')
	// quotes doubled for VBScript, so cmd receives ""node" "main" --headless >> "log" 2>&1"
	assert.ok(v.includes('sh.Run "cmd.exe /d /s /c """"C:\\Program Files\\nodejs\\node.exe"" ""C:\\src\\g\\dist\\main.mjs"" --headless >> ""C:\\logs\\g.log"" 2>&1""", 0, True'), v)
	assert.match(v, /WScript\.Sleep 60000/, 'lost the 60 s restart floor launchd had')
	assert.equal(v.match(/FileExists\(WScript\.ScriptFullName\)/g)?.length, 2)
	assert.ok(v.includes('\r\n'), 'wscript reads CRLF files; LF alone is untested there')
})

test('a path cmd would mangle is refused, not half-run', () => {
	assert.equal(unsafePath('C:\\100%\\node.exe'), true)
	assert.equal(unsafePath('C:\\a"b'), true)
	assert.equal(unsafePath('C:\\Program Files (x86)\\node & co\\node.exe'), false, 'quoted, & is literal')
})

test('our launcher, its cmd and its node are found; a dev server is not ours', () => {
	const p = serviceProcs(table, VBS.toUpperCase())
	assert.deepEqual(p.launchers, [700], 'the file match must ignore case, as Windows paths do')
	assert.deepEqual(p.tree, [800, 900])
	assert.equal(p.node, 900)
	assert.deepEqual(serviceProcs(table, 'C:\\elsewhere\\other.vbs'), { launchers: [], tree: [], node: null })
})

function harness() {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-winsvc-'))
	const killed: number[] = []
	const launched: string[] = []
	let live = true
	const svc = windowsService({
		// the fixture's launcher sits in a Startup folder; point ours at the same path
		table: () => (live ? table : new Map()),
		kill: (pid) => {
			killed.push(pid)
			live = false
		},
		launch: (f) => launched.push(f),
		startup: () => path.win32.dirname(VBS),
		logs: () => dir,
		node: 'C:\\Program Files\\nodejs\\node.exe',
	})
	return { svc, killed, launched, dir }
}

test('loaded, pid and stop read the same table', () => {
	const h = harness()
	assert.equal(h.svc.file(), VBS)
	assert.equal(h.svc.loaded(), true)
	assert.equal(h.svc.pid(), '900')
	h.svc.stop()
	// The launcher first, or it restarts node between the two kills. A parent's death does
	// not take its children on Windows, so the whole tree goes.
	assert.deepEqual(h.killed, [700, 800, 900])
	assert.equal(h.svc.loaded(), false)
	assert.equal(h.svc.lastExit(), null)
})

test('start replaces a running copy before launching a new one', () => {
	const h = harness()
	assert.deepEqual(h.svc.start(), { ok: true, note: 'started' })
	assert.deepEqual(h.killed, [700, 800, 900])
	assert.deepEqual(h.launched, [VBS])
})

test('the launcher is written as UTF-16 with a BOM, so a non-ASCII profile path survives', () => {
	// Windows Script Host reads any other .vbs in the ANSI code page: as UTF-8, C:\Users\Zoë
	// reached cmd garbled and node never started (review).
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-winsvc-'))
	// The service joins Windows paths, so on a Mac its file is one long relative name with
	// backslashes in it: written from the temp folder, or it lands in the checkout.
	const back = process.cwd()
	process.chdir(dir)
	let bytes: Buffer
	try {
		const svc = windowsService({ table: () => new Map(), kill: () => {}, launch: () => {}, startup: () => 'C:\\S', logs: () => 'C:\\L', node: 'C:\\Users\\Zoë\\node\\node.exe' })
		assert.equal(svc.install('C:\\Users\\Zoë\\guildhall').ok, true)
		bytes = fs.readFileSync(svc.file())
	} finally {
		process.chdir(back)
	}
	assert.deepEqual([...bytes.subarray(0, 2)], [0xff, 0xfe])
	assert.match(bytes.subarray(2).toString('utf16le'), /C:\\Users\\Zoë\\guildhall\\dist\\main\.mjs/)
})

test('stop says so when the process table cannot be read, instead of stopping nothing silently', () => {
	const svc = windowsService({ table: () => undefined, kill: () => assert.fail('nothing is known to kill'), launch: () => {}, startup: () => 'C:\\S', logs: () => 'C:\\L', node: 'C:\\node.exe' })
	assert.equal(svc.stop(), false)
	assert.equal(harness().svc.stop(), true)
})

test('install refuses a checkout path that cannot be quoted for cmd', () => {
	const h = harness()
	const r = h.svc.install('C:\\100%\\guildhall')
	assert.equal(r.ok, false)
	assert.match((r as { why: string }).why, /100%/)
})
