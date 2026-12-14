/**
 * The requester's side of a grant, against a real server: ask, be approved, keep the token
 * private, use it, lose it on revoke — and never print it.
 */
import assert from 'node:assert/strict'
import test, { after } from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import http from 'node:http'

process.env.GUILDHALL_CONFIG_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-remote-'))

import { createServer } from '../serve.ts'
import { issue } from '../auth.ts'
import { setControlPass } from '../controlauth.ts'
import { gridText, remote, target } from './remote.ts'
import { grantsLink, selfGrantsLink } from '../notify.ts'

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

/**
 * The asking computer tells the owner's phone. Against a real guildhall (the target) and a
 * stand-in ntfy server on loopback, so what is checked is the body that actually arrived.
 */
test('the asking computer notifies the phone through its own ntfy settings, and never prints the topic', async () => {
	// `::` so `localhost` reaches it whichever family it resolves to.
	const srv = createServer({ port: 0, host: '127.0.0.1', demo: true, control: () => true })
	await new Promise<void>((r) => srv.listen(0, '::', () => r()))
	const bodies: Record<string, unknown>[] = []
	const ntfy = http.createServer((req, res) => {
		let raw = ''
		req.on('data', (c) => (raw += c))
		req.on('end', () => {
			// POSTs only: a port scanner on the test machine (a local dashboard's probe) was seen
			// sending GET / to this listener mid-test.
			if (req.method === 'POST') bodies.push(JSON.parse(raw))
			res.end('{}')
		})
	})
	await new Promise<void>((r) => ntfy.listen(0, '127.0.0.1', () => r()))
	const cfgFile = path.join(process.env.GUILDHALL_CONFIG_DIR!, 'config.json')
	after(() => {
		srv.close()
		ntfy.close()
		fs.rmSync(cfgFile, { force: true })
	})
	const port = (srv.address() as { port: number }).port
	const TOPIC = 'TEST-ONLY-topic-never-printed'

	/** Ask, and deny it as soon as it shows up so the command ends: the notification goes out
	 *  before the command starts waiting, so the answer does not matter here. */
	const ask = async (host: string) => {
		const deny = (async () => {
			for (let i = 0; i < 50; i++) {
				const list = (await (await fetch(`http://127.0.0.1:${port}/api/grants`, { headers: owner })).json()) as { pending: { id: string }[] }
				if (list.pending[0]) return fetch(`http://127.0.0.1:${port}/api/grant/deny`, { method: 'POST', headers: owner, body: JSON.stringify({ id: list.pending[0].id }) })
				await new Promise((r) => setTimeout(r, 100))
			}
		})()
		const out = await printed(() => remote([host, 'request', '15']))
		await deny
		return out
	}

	// No notify settings: nothing is sent, and it says where to approve instead.
	fs.rmSync(cfgFile, { force: true })
	const plain = await ask(`127.0.0.1:${port}`)
	assert.equal(bodies.length, 0)
	assert.match(plain.text, /Your phone was not notified \(no notify settings on this computer\) — approve it in 127\.0\.0\.1:\d+'s browser or the Guildhall app\./)

	fs.writeFileSync(cfgFile, JSON.stringify({ notify: { url: `http://127.0.0.1:${(ntfy.address() as { port: number }).port}`, topic: TOPIC } }))
	const sent = await ask(`LocalHost:${port}`)
	assert.equal(bodies.length, 1, sent.text)
	const b = bodies[0]!
	const code = /code (\d{4})/.exec(sent.text)![1]
	const me = os.hostname().split('.')[0]
	assert.equal(b.topic, TOPIC)
	assert.equal(b.title, 'localhost — a computer asks for control')
	assert.equal(b.message, `code ${code} · ${me} asks for 15 min`)
	assert.equal(b.priority, 4)
	assert.deepEqual(b.tags, ['key'])
	// The app depends on exactly this form (ios/API.md §9.1): host lowercased, port written out.
	assert.equal(b.click, `guildhall://grants?computer=localhost:${port}`)
	assert.match(sent.text, /Sent a notification to your phone\./)
	assert.ok(!sent.text.includes(TOPIC) && !plain.text.includes(TOPIC), 'the topic is never printed')
})

test('the default port is written into the link, and a computer names itself by its host name', () => {
	assert.equal(grantsLink(target('PC')!.host, target('PC')!.port), 'guildhall://grants?computer=pc:4319')
	assert.equal(selfGrantsLink('Studio-Mac.local', 4400), 'guildhall://grants?computer=studio-mac:4400')
	// Not a DNS label, so it cannot be a MagicDNS name: name no computer rather than a wrong one.
	assert.equal(selfGrantsLink('my pc', 4319), 'guildhall://grants')
})
