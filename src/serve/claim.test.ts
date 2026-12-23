import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import net from 'node:net'
import os from 'node:os'
import path from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'

process.env.GUILDHALL_CONFIG_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-claim-'))
const { HOLD_MS, claimPort, claimed, dropClaim } = await import('./claim.ts')

test('claim: a room sees the service has the port, until the claim is old or dropped', () => {
	assert.equal(claimed(4801), false, 'no claim, no waiting')
	claimPort(4801, 1_000, 42)
	assert.equal(claimed(4801, 1_000 + HOLD_MS - 1, 7), true)
	assert.equal(claimed(4801, 1_000 + HOLD_MS, 7), false, 'a service that is gone does not keep the port')
	assert.equal(claimed(4801, 2_000, 42), false, 'its own claim is not somebody else')
	assert.equal(claimed(4802, 2_000, 7), false, 'another port is another matter')
	dropClaim(4801)
	assert.equal(claimed(4801, 2_000, 7), false)
})

test('claim: it outlives the Windows launcher’s sleep between runs', () => {
	const vbs = fs.readFileSync(new URL('../platform/service-win32.ts', import.meta.url), 'utf8')
	const sleep = Number(/WScript\.Sleep (\d+)/.exec(vbs)?.[1])
	assert.ok(sleep > 0 && HOLD_MS >= sleep + 15_000, `a ${sleep} ms gap needs a longer hold than ${HOLD_MS}`)
})

test('claim: a headless service waits for a guildhall to let go of its port, then serves', { timeout: 40_000 }, async () => {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-claim-run-'))
	// The holder's file is named main.mjs, which is how a guildhall is told from anything else.
	const holder = path.join(dir, 'main.mjs')
	fs.writeFileSync(holder, `import net from 'node:net'; const s = net.createServer().listen(0, '127.0.0.1', () => console.log(s.address().port)); setTimeout(() => s.close(), 6000); setTimeout(() => {}, 60000)`)
	const old = spawn(process.execPath, [holder], { stdio: ['ignore', 'pipe', 'ignore'] })
	const port = Number(await new Promise<string>((r) => old.stdout.once('data', (b) => r(String(b)))))
	fs.writeFileSync(path.join(dir, 'config.json'), JSON.stringify({ host: '127.0.0.1', port }))
	const root = fileURLToPath(new URL('../../', import.meta.url))
	const service = spawn(process.execPath, ['--import', 'tsx', 'src/main.ts', '--headless', '--demo', '--no-awake'], { cwd: root, env: { ...process.env, GUILDHALL_CONFIG_DIR: dir }, stdio: ['ignore', 'pipe', 'pipe'] })
	let log = ''
	service.stdout.on('data', (b) => (log += b))
	service.stderr.on('data', (b) => (log += b))
	try {
		const announced = () => fs.existsSync(path.join(dir, 'servers', `${service.pid}.json`))
		for (let i = 0; i < 150 && !announced() && service.exitCode === null; i++) await new Promise((r) => setTimeout(r, 200))
		assert.ok(announced(), `the service gave up instead of waiting: ${log}`)
		await new Promise<void>((ok, no) => net.connect(port, '127.0.0.1').once('connect', function (this: net.Socket) { this.destroy(); ok() }).once('error', no))
	} finally {
		service.kill()
		old.kill()
	}
})
