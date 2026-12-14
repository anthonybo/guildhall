/**
 * /api/spawn asks whether the host a new tab will open in can be driven — not whether any
 * host can. cmux is first here and missing; herdr, second, answers.
 */
import assert from 'node:assert/strict'
import test, { after } from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-serve-spawn-'))
const log = path.join(dir, 'calls')
const fake = path.join(dir, 'herdr')
// A herdr whose server answers, recording every call.
fs.writeFileSync(fake, `#!/bin/sh\nprintf '%s\\n' "$*" >> '${log}'\necho '{"result":{"snapshot":{}}}'\n`, { mode: 0o755 })
process.env.GUILDHALL_HERDR = fake
process.env.GUILDHALL_CMUX = path.join(dir, 'no-cmux-here')
process.env.GUILDHALL_CONFIG_DIR = dir
process.env.GUILDHALL_TERMINALS = 'cmux,herdr'
// Run from a cmux pane, this would let cmux answer without asking its (missing) binary.
delete process.env.CMUX_SOCKET_CAPABILITY

const { createServer } = await import('./serve.ts')
const { setControlPass } = await import('./controlauth.ts')
const { issue } = await import('./auth.ts')
setControlPass('TEST-ONLY-not-a-real-passphrase') // allow-secret: a test fixture, and it says so

after(() => fs.rmSync(dir, { recursive: true, force: true }))

test('a spawn is refused when the host it would open in cannot be driven, though another can', async () => {
	const srv = createServer({ port: 0, host: '127.0.0.1', demo: true, control: () => true, onSend: () => {} })
	await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))
	after(() => srv.close())
	const port = (srv.address() as { port: number }).port
	// No password at all: a pass on reach would show as 401, a refusal as 503.
	const res = await fetch(`http://127.0.0.1:${port}/api/spawn`, { method: 'POST', body: '{"dir":"/x"}', headers: { cookie: `gh_sid=${issue()}` } })
	const text = await res.text()
	assert.equal(res.status, 503, text)
	assert.ok(!fs.existsSync(log), `herdr was asked, though no tab opens there: ${fs.existsSync(log) ? fs.readFileSync(log, 'utf8') : ''}`)
	srv.close()
})
