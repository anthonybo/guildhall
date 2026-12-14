/**
 * The requester's side of a grant, against a real server: ask, be approved, keep the token
 * private, use it, lose it on revoke — and never print it.
 */
import assert from 'node:assert/strict'
import test, { after } from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

process.env.GUILDHALL_CONFIG_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-remote-'))

import { createServer } from '../serve.ts'
import { issue } from '../auth.ts'
import { setControlPass } from '../controlauth.ts'
import { gridText, remote, target } from './remote.ts'

const PASS = 'TEST-ONLY-remote-not-a-real-passphrase' // allow-secret: a test fixture, and it says so
setControlPass(PASS)
const owner = { 'x-guildhall-control': PASS, cookie: `gh_sid=${issue()}`, 'content-type': 'application/json' }

test('a host names a port and a private file', () => {
	assert.equal(target('pc')?.name, 'pc:4319')
	assert.equal(target('pc:4400')?.base, 'http://pc:4400')
	assert.match(target('pc:4400')!.file, /grants[\\/]pc_4400\.json$/)
	assert.equal(target('pc/../../x'), null)
	assert.equal(target('http://pc'), null)
})

test('a screen grid becomes plain text, spans at their columns', () => {
	const rows = gridText({
		rows: 3,
		row_spans: [
			{ row: 0, column: 0, text: 'ab' },
			{ row: 0, column: 4, text: 'cd' },
			{ row: 2, column: 1, text: 'x  ' },
		],
	})
	assert.deepEqual(rows, ['ab  cd', '', ' x'])
})

/** Everything printed while `f` runs, out and err together. */
async function printed(f: () => Promise<number>) {
	const out: string[] = []
	const [log, err] = [console.log, console.error]
	console.log = (...a: unknown[]) => void out.push(a.join(' '))
	console.error = console.log
	try {
		const code = await f()
		return { code, text: out.join('\n') }
	} finally {
		;[console.log, console.error] = [log, err]
	}
}

test('request, approve, use, revoke — and the token is never printed', async () => {
	const srv = createServer({ port: 0, host: '127.0.0.1', demo: true, control: () => true })
	await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))
	after(() => srv.close())
	const port = (srv.address() as { port: number }).port
	const host = `127.0.0.1:${port}`
	const base = `http://${host}`

	assert.match((await printed(() => remote([host, 'sessions']))).text, /no grant for .* request/)

	// The owner approves as soon as the request shows up, as a person at the PC would.
	const approve = (async () => {
		for (let i = 0; i < 50; i++) {
			const list = (await (await fetch(`${base}/api/grants`, { headers: owner })).json()) as { pending: { id: string; minutes: number }[] }
			if (list.pending[0]) return fetch(`${base}/api/grant/approve`, { method: 'POST', headers: owner, body: JSON.stringify({ id: list.pending[0].id, minutes: list.pending[0].minutes }) })
			await new Promise((r) => setTimeout(r, 100))
		}
	})()
	const asked = await printed(() => remote([host, 'request', '15']))
	await approve
	assert.equal(asked.code, 0, asked.text)
	assert.match(asked.text, /Asked 127\.0\.0\.1:\d+ for control for 15 min\. Check it shows code \d{4} and approve it there\./)
	assert.match(asked.text, /approved until \d\d:\d\d/)

	const file = target(host)!.file
	const stored = JSON.parse(fs.readFileSync(file, 'utf8'))
	if (process.platform !== 'win32') assert.equal(fs.statSync(file).mode & 0o777, 0o600)
	assert.ok(!asked.text.includes(stored.token), 'the token is not printed')

	const st = await printed(() => remote([host, 'status']))
	assert.match(st.text, /grant for 127\.0\.0\.1:\d+ until \d\d:\d\d \(1[45] min left\)/)
	const list = await printed(() => remote([host, 'sessions']))
	assert.equal(list.code, 0, list.text)
	assert.match(list.text, /tidepool/)
	assert.ok(!list.text.includes(stored.token))
	// a session that does not exist: refused, and nothing is typed anywhere
	const sent = await printed(() => remote([host, 'send', 'nobody-TEST-ONLY', 'hello']))
	assert.equal(sent.code, 1)
	assert.match(sent.text, /no such session/)

	const { active } = (await (await fetch(`${base}/api/grants`, { headers: owner })).json()) as { active: { id: string }[] }
	await fetch(`${base}/api/grant/revoke`, { method: 'POST', headers: owner, body: JSON.stringify({ id: active[0].id }) })
	const gone = await printed(() => remote([host, 'sessions']))
	assert.equal(gone.code, 1)
	assert.match(gone.text, /refused the grant/)
})

test('an unreachable host is said plainly', async () => {
	fs.mkdirSync(path.dirname(target('127.0.0.1:1')!.file), { recursive: true })
	fs.writeFileSync(target('127.0.0.1:1')!.file, JSON.stringify({ host: '127.0.0.1:1', token: 'TEST-ONLY-token', expires: Date.now() + 60_000 }))
	const r = await printed(() => remote(['127.0.0.1:1', 'sessions']))
	assert.equal(r.code, 1)
	assert.match(r.text, /cannot reach http:\/\/127\.0\.0\.1:1/)
	assert.equal((await printed(() => remote(['127.0.0.1:1']))).code, 2)
})
