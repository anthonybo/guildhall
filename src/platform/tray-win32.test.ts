/**
 * The Windows tray's install: the compiler it looks for, what it compiles, the Startup
 * launcher it writes, and the order it does things in. Runs anywhere; nothing is compiled
 * or started (tools/check-tray.ts does that on Windows CI).
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { cscArgs, cscPath, launcher, sources, trayOff, trayOn, type TrayDeps } from './tray-win32.ts'

test('the C# compiler is the one .NET Framework 4 puts in Windows, 64-bit first', () => {
	const env = { WINDIR: 'C:\\Windows' }
	const x64 = 'C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\csc.exe'
	const x86 = 'C:\\Windows\\Microsoft.NET\\Framework\\v4.0.30319\\csc.exe'
	assert.equal(cscPath(env, (p) => p === x64 || p === x86), x64)
	assert.equal(cscPath(env, (p) => p === x86), x86)
	assert.equal(cscPath(env, () => false), null)
})

test('it compiles every .cs in windows/tray as a windowless program with WinForms and JSON', () => {
	const files = sources()
	assert.ok(files.some((f) => f.endsWith('Program.cs')))
	assert.ok(files.every((f) => f.endsWith('.cs')))
	const args = cscArgs('C:\\out\\guildhall-tray.exe', files)
	for (const a of ['/target:winexe', '/out:C:\\out\\guildhall-tray.exe', '/r:System.Windows.Forms.dll', '/r:System.Web.Extensions.dll', '/r:System.Core.dll']) assert.ok(args.includes(a), a)
	assert.deepEqual(args.slice(-files.length), files)
})

test('the launcher restarts a crash and stops on Quit or when it is deleted', () => {
	const text = launcher('C:\\c\\guildhall-tray.exe', 'C:\\Program Files\\nodejs\\node.exe', 'C:\\g\\dist\\main.mjs', 'C:\\Users\\TEST-ONLY\\.config\\guildhall')
	assert.match(text, /rc = sh\.Run\("""C:\\c\\guildhall-tray\.exe"" --node ""C:\\Program Files\\nodejs\\node\.exe"" --entry ""C:\\g\\dist\\main\.mjs"" --config ""C:\\Users\\TEST-ONLY\\\.config\\guildhall""", 0, True\)/)
	assert.match(text, /If rc = 0 Then Exit Do/)
	assert.match(text, /If Not fso\.FileExists\(WScript\.ScriptFullName\) Then Exit Do/)
})

function deps(over: Partial<TrayDeps> = {}) {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-tray-'))
	const order: string[] = []
	const d: TrayDeps = {
		csc: () => 'C:\\csc.exe',
		compile: () => (order.push('compile'), { ok: true, out: '' }),
		quit: () => void order.push('quit'),
		launch: () => void order.push('launch'),
		startup: () => path.join(dir, 'Startup'),
		exe: () => path.join(dir, 'tray', 'guildhall-tray.exe'),
		node: 'C:\\node.exe',
		main: 'C:\\g\\dist\\main.mjs',
		config: 'C:\\cfg',
		files: () => ['Program.cs'],
		...over,
	}
	return { d, dir, order }
}

test('on: the running tray quits before the .exe is rebuilt, then Startup is written and it starts', () => {
	const { d, dir, order } = deps()
	const r = trayOn(d)
	assert.equal(r.ok, true)
	assert.deepEqual(order, ['quit', 'compile', 'launch'], 'Windows will not overwrite a running .exe')
	const vbs = fs.readFileSync(path.join(dir, 'Startup', 'guildhall-tray.vbs'))
	assert.deepEqual([...vbs.subarray(0, 2)], [0xff, 0xfe], 'UTF-16LE with a BOM, the one encoding WSH reads as Unicode')
})

test('on: no compiler, or a build that fails, says why and starts nothing', () => {
	const none = deps({ csc: () => null })
	assert.match((trayOn(none.d) as { why: string }).why, /no C# compiler/)
	assert.deepEqual(none.order, [])
	const broken = deps({ compile: () => ({ ok: false, out: 'TEST-ONLY error CS1002' }) })
	assert.match((trayOn(broken.d) as { why: string }).why, /did not build:\nTEST-ONLY error CS1002/)
	assert.ok(!broken.order.includes('launch'))
	assert.equal(fs.existsSync(path.join(broken.dir, 'Startup', 'guildhall-tray.vbs')), false)
})

test('on: a path with a quote in it is refused rather than half-quoted', () => {
	const { d, order } = deps({ node: 'C:\\odd"name\\node.exe' })
	assert.equal(trayOn(d).ok, false)
	assert.deepEqual(order, [])
})

test('off: removes the launcher first, so a crash cannot bring it back, then quits the tray', () => {
	const { d, dir, order } = deps()
	trayOn(d)
	order.length = 0
	assert.equal(trayOff(d).ok, true)
	assert.equal(fs.existsSync(path.join(dir, 'Startup', 'guildhall-tray.vbs')), false)
	assert.deepEqual(order, ['quit'])
})
