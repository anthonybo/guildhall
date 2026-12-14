/**
 * Opening a new tab when herdr is a host: the new pane must reach whatever answers the new
 * folder's trust prompt, and the reach check must ask the host the tab will open in.
 *
 * A stand-in herdr records every call; cmux points at a binary that does not exist. Nothing
 * here can reach a real terminal.
 */
import assert from 'node:assert/strict'
import test, { after, beforeEach } from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import type { KeyName, PaneRef } from './terminal/index.ts'

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-spawn-'))
const log = path.join(dir, 'calls')
// A node script, not sh, so this runs on Windows too — herdr is the Windows host. The
// runner starts a .mjs GUILDHALL_HERDR with node (see cliRunner).
const fake = path.join(dir, 'herdr.mjs')
// Answers as herdr 0.9.5 does for the calls a spawn makes; a fresh shell is idle at once.
fs.writeFileSync(
	fake,
	`import fs from 'node:fs'
const a = process.argv.slice(2)
fs.appendFileSync(${JSON.stringify(log)}, a.join(' ') + '\\n')
const answers = {
	'workspace create': {"result":{"workspace":{"workspace_id":"w3"},"root_pane":{"pane_id":"w3:p1"}}},
	'pane process-info': {"result":{"process_info":{"shell_pid":5,"foreground_process_group_id":5}}},
	'api snapshot': {"result":{"snapshot":{}}},
}
console.log(JSON.stringify(answers[a[0] + ' ' + a[1]] ?? {"result":{"type":"ok"}}))
`,
)
process.env.GUILDHALL_HERDR = fake
process.env.GUILDHALL_CMUX = path.join(dir, 'no-cmux-here')
process.env.GUILDHALL_CONFIG_DIR = dir
const ROOT = path.join(dir, 'projects')
process.env.GUILDHALL_PROJECTS = ROOT
const project = path.join(ROOT, 'TEST-ONLY-project')
fs.mkdirSync(path.join(project, '.git'), { recursive: true })
// herdr first, as it is by default off the Mac: the new tab opens there.
process.env.GUILDHALL_TERMINALS = 'herdr'

const { spawn, trustNew } = await import('./control.ts')
const { hostOf } = await import('./terminal/index.ts')

const calls = () => (fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n') : [])
beforeEach(() => fs.rmSync(log, { force: true }))
after(() => fs.rmSync(dir, { recursive: true, force: true }))

/** A trust prompt that moves to "yes" once ▼ is pressed; keys go to the real herdr host. */
function prompt() {
	let down = false
	return {
		read: async () => ({ ok: true as const, text: down ? '❯ Yes, I trust this folder' : 'Is this a project you created or one you trust?' }),
		press: async (pane: PaneRef, key: KeyName) => {
			const r = await hostOf(pane.host)!.key(pane, key)
			if (r.ok && key === 'down') down = true
			return r
		},
		wait: async () => {},
	}
}

test("a spawn hands back the new pane, and the trust prompt is answered in it", async () => {
	const made = await spawn(project, 'TEST-ONLY')
	assert.ok(made.ok, JSON.stringify(made))
	assert.equal(made.text, 'w3')
	assert.deepEqual(made.pane, { host: 'herdr', workspace: 'w3', surface: 'w3:p1' })
	assert.equal(await trustNew(made.pane!, prompt()), true)
	assert.ok(calls().includes('pane send-keys w3:p1 down'), calls().join(' | '))
	assert.ok(calls().includes('pane send-keys w3:p1 enter'), calls().join(' | '))
	// What the route passed before: the workspace alone, which herdr will not press into.
	assert.equal(await trustNew(made.text, prompt()), false)
})
