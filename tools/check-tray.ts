/**
 * Build the Windows tray exactly as `guildhall --set-tray on` does and run its self-test
 * against a made-up room. Windows only: CI runs it after `npm run check`
 * (.github/workflows/check.yml), and it is the one place the C# is compiled before it
 * reaches someone's machine.
 *
 *     npx tsx tools/check-tray.ts
 */
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { cscArgs, cscPath, sources } from '../src/platform/tray-win32.ts'

if (process.platform !== 'win32') {
	console.log('check-tray: Windows only, skipped')
	process.exit(0)
}

const csc = cscPath()
assert.ok(csc, 'no C# compiler at %WINDIR%\\Microsoft.NET\\Framework64\\v4.0.30319\\csc.exe')
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-tray-'))
const exe = path.join(dir, 'guildhall-tray.exe')
const built = spawnSync(csc, cscArgs(exe, sources()), { encoding: 'utf8' })
if (built.status !== 0) {
	console.error(built.stdout, built.stderr)
	process.exit(1)
}
console.log(`check-tray: built ${exe}`)

// A room as barfile.ts writes it: fresh, one session waiting, one working, one done.
const session = (id: string, proj: string, state: string, extra: object = {}) => ({ id, name: proj, proj, state, stale: 90_000, title: `TEST-ONLY ${proj}`, ...extra })
fs.writeFileSync(
	path.join(dir, 'bar.json'),
	JSON.stringify({
		at: Date.now(),
		version: 'TEST-ONLY',
		sessions: [
			session('a', 'orchard', 'needs', { doing: 'asks to run a command', ctxUsed: 90_000, ctxLimit: 200_000, level: 3, unread: true }),
			session('b', 'orchard', 'working', { doing: 'editing a file', agent: 'codex', tab: 2 }),
			session('c', 'willow', 'done', { agent: 'qwen' }),
		],
	}),
)
fs.writeFileSync(path.join(dir, 'usage.json'), JSON.stringify({ at: Date.now(), cost: 1.5, limits: [{ kind: 'session', percent: 42, resetsAt: new Date(Date.now() + 3_600_000).toISOString() }] }))

const run = spawnSync(exe, ['--self-test', dir], { encoding: 'utf8', timeout: 60_000 })
const out = `${run.stdout}${run.stderr}`
console.log(out.trim())
assert.equal(run.status, 0, 'the self-test failed')
assert.match(out, /reachable=True mood=NeedsYou sessions=3 need=1 working=1/)
assert.match(out, /icons=96/)
assert.match(out, /panel=ok/)

// A room nobody has written for a minute is not running.
fs.writeFileSync(path.join(dir, 'bar.json'), JSON.stringify({ at: Date.now() - 60_000, sessions: [] }))
const stale = spawnSync(exe, ['--self-test', dir], { encoding: 'utf8', timeout: 60_000 })
assert.match(`${stale.stdout}`, /reachable=False mood=Unknown/)
console.log('check-tray: ok')
