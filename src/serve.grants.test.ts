/**
 * Grants through the real server: asking, approving with the control password, using the
 * token in place of both the passcode and the password, and every refusal around that.
 *
 * Two source addresses on one machine: the server listens on `::`, so a request to
 * 127.0.0.1 arrives as IPv4 and one to [::1] as IPv6 — two different callers to the
 * address binding, both allowed to control.
 */
import assert from 'node:assert/strict'
import test, { after, beforeEach } from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import http from 'node:http'

process.env.GUILDHALL_CONFIG_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-serve-grants-'))
// /api/projects and /api/closed ask whether cmux can be driven before the password; this
// lets them reach the lockout check outside cmux too. Nothing is typed by these tests.
process.env.CMUX_SOCKET_CAPABILITY ??= 'TEST-ONLY-no-cmux-needed'

import { createServer } from './serve.ts'
import { issue } from './auth.ts'
import { resetControlThrottle, setControlPass } from './controlauth.ts'
import { resetGrants } from './grants.ts'
import type { Call, GrantEvent } from './serve/http.ts'
import { actor, controlPasses, ourHost } from './serve/grants.ts'

const PASS = 'TEST-ONLY-grants-not-a-real-passphrase' // allow-secret: a test fixture, and it says so
setControlPass(PASS)

const events: GrantEvent[] = []
const sends: (string | undefined)[] = []
let on = true
const srv = createServer({ port: 0, host: '127.0.0.1', demo: true, control: () => on, onSend: (_p, _t, _ok, by) => sends.push(by), onGrant: (e) => events.push(e) })
await new Promise<void>((r) => srv.listen(0, '::', () => r()))
after(() => srv.close())
const port = (srv.address() as { port: number }).port

beforeEach(() => {
	resetGrants()
	resetControlThrottle()
	events.length = 0
	on = true
})

const V4 = `http://127.0.0.1:${port}`
const V6 = `http://[::1]:${port}`

/** No cookie anywhere: a grant has to stand on its own. */
async function hit(base: string, p: string, init: RequestInit & { headers?: Record<string, string> } = {}) {
	const res = await fetch(base + p, { ...init, redirect: 'manual' })
	return { status: res.status, text: await res.text() }
}
const post = (base: string, p: string, body: unknown, headers: Record<string, string> = {}) =>
	hit(base, p, { method: 'POST', body: JSON.stringify(body), headers: { 'content-type': 'application/json', ...headers } })
/** The owner's browser: signed in with the passcode, and holding the control password. */
const owner = { 'x-guildhall-control': PASS, cookie: `gh_sid=${issue()}` }

/** Ask from `base`, approve as the owner, collect: the token. */
async function granted(base = V4, minutes = 15) {
	const ask = await post(base, '/api/grant/request', { label: 'the mac', minutes })
	assert.equal(ask.status, 200, ask.text)
	const { id } = JSON.parse(ask.text)
	const ok = await post(V4, '/api/grant/approve', { id, minutes }, owner)
	assert.equal(ok.status, 200, ok.text)
	const got = await hit(base, `/api/grant/request?id=${id}`)
	assert.equal(got.status, 200, got.text)
	const a = JSON.parse(got.text)
	assert.equal(a.state, 'approved')
	return { id, token: a.token as string }
}

test('ask, wait, approve, collect the token once, then use it for viewing and control', async () => {
	const ask = await post(V4, '/api/grant/request', { label: 'the mac', minutes: 15 })
	assert.equal(ask.status, 200, ask.text)
	const { id, code, minutes } = JSON.parse(ask.text)
	assert.match(code, /^\d{4}$/)
	assert.equal(minutes, 15)
	assert.equal(events[0]?.kind, 'asked')
	assert.equal(events[0]?.code, code, 'the code is announced on this machine')

	const wait = await hit(V4, `/api/grant/request?id=${id}`)
	assert.deepEqual(JSON.parse(wait.text), { state: 'pending', code })

	const list = await hit(V4, '/api/grants', { headers: owner })
	assert.equal(list.status, 200, list.text)
	assert.equal(JSON.parse(list.text).pending[0].code, code)

	assert.equal((await post(V4, '/api/grant/approve', { id, minutes: 15 }, owner)).status, 200)
	const got = JSON.parse((await hit(V4, `/api/grant/request?id=${id}`)).text)
	assert.equal(got.state, 'approved')
	assert.match(got.token, /^[A-Za-z0-9_-]{43}$/)
	assert.ok(got.expires > Date.now() + 14 * 60_000 && got.expires <= Date.now() + 15 * 60_000)
	assert.equal((await hit(V4, `/api/grant/request?id=${id}`)).status, 404, 'the token is handed out once')

	const g = { 'x-guildhall-grant': got.token }
	const sessions = await hit(V4, '/api/sessions', { headers: g })
	assert.equal(sessions.status, 200, 'a grant stands in for the view passcode')
	const look = await post(V4, '/api/look', { id: 'tidepool' }, g)
	assert.equal(look.status, 200, `a grant stands in for the control password: ${look.text}`)

	const listed = await hit(V4, '/api/grants', { headers: owner })
	assert.ok(!listed.text.includes(got.token), 'the token is never listed')
	assert.equal(JSON.parse(listed.text).active.length, 1)
})

test('what a grant does is announced under its name', async () => {
	const { token } = await granted()
	// Through the send route as far as it goes without typing anything: an unknown session.
	const r = await post(V4, '/api/send', { id: 'nobody-TEST-ONLY', text: 'hi' }, { 'x-guildhall-grant': token })
	assert.equal(r.status, 404, r.text)
	// The name the routes pass to onSend, from the same check they make.
	const call = { req: { headers: { 'x-guildhall-grant': token } }, addr: '::ffff:127.0.0.1' } as unknown as Call
	assert.equal(controlPasses(call), true)
	assert.equal(actor(call), 'grant the mac')
	const plain = { req: { headers: { 'x-guildhall-control': PASS } }, addr: '127.0.0.1' } as unknown as Call
	assert.equal(controlPasses(plain), true)
	assert.equal(actor(plain), undefined, 'a password send stays "remote"')
	assert.equal(sends.length, 0, 'nothing was sent')
})

test('denied is said once, and a denied request cannot then be approved', async () => {
	const { id } = JSON.parse((await post(V4, '/api/grant/request', {})).text)
	assert.equal((await post(V4, '/api/grant/deny', { id }, owner)).status, 200)
	assert.deepEqual(JSON.parse((await hit(V4, `/api/grant/request?id=${id}`)).text), { state: 'denied' })
	assert.equal((await post(V4, '/api/grant/approve', { id }, owner)).status, 404)
})

test('only the address that asked is told the answer', async () => {
	const { id } = JSON.parse((await post(V4, '/api/grant/request', {})).text)
	assert.equal((await hit(V6, `/api/grant/request?id=${id}`)).status, 404)
	await post(V4, '/api/grant/approve', { id }, owner)
	assert.equal((await hit(V6, `/api/grant/request?id=${id}`)).status, 404, 'not even once approved')
	assert.equal(JSON.parse((await hit(V4, `/api/grant/request?id=${id}`)).text).state, 'approved')
})

test('a grant presented from another address is refused, and counted', async () => {
	const { token } = await granted(V4)
	const g = { 'x-guildhall-grant': token }
	assert.equal((await hit(V6, '/api/sessions', { headers: g })).status, 401)
	assert.equal((await post(V6, '/api/look', { id: 'tidepool' }, g)).status, 401)
	assert.equal((await post(V4, '/api/look', { id: 'tidepool' }, g)).status, 200, 'still fine from where it was given')
})

test('a revoked grant is refused', async () => {
	const { id, token } = await granted()
	assert.equal((await post(V4, '/api/grant/revoke', { id }, owner)).status, 200)
	assert.equal((await hit(V4, '/api/sessions', { headers: { 'x-guildhall-grant': token } })).status, 401)
	assert.equal(events.at(-1)?.kind, 'revoked')
})

test('a grant cannot list, approve, deny or revoke grants', async () => {
	const { id, token } = await granted()
	const g = { 'x-guildhall-grant': token }
	const other = JSON.parse((await post(V6, '/api/grant/request', {})).text).id
	assert.equal((await hit(V4, '/api/grants', { headers: g })).status, 403)
	assert.equal((await post(V4, '/api/grant/approve', { id: other, minutes: 480 }, g)).status, 403)
	assert.equal((await post(V4, '/api/grant/deny', { id: other }, g)).status, 403)
	assert.equal((await post(V4, '/api/grant/revoke', { id }, g)).status, 403)
	// not even riding along with the real password
	assert.equal((await post(V4, '/api/grant/approve', { id: other }, { ...owner, ...g })).status, 403)
	assert.equal((await hit(V4, '/api/grants', { headers: owner })).text.includes(other), true, 'the other request is still waiting')
})

test('a wrong grant counts toward the control lockout', async () => {
	await granted()
	const bad = { 'x-guildhall-grant': 'TEST-ONLY-not-a-grant-aaaaaaaaaaaaaaaaaaaaaaaa' }
	for (let i = 0; i < 5; i++) assert.equal((await post(V4, '/api/look', { id: 'tidepool' }, bad)).status, 401)
	// locked now, even for the right password
	assert.equal((await post(V4, '/api/look', { id: 'tidepool' }, owner)).status, 429)
})

test('a wrong grant on the view gate counts too', async () => {
	const bad = { 'x-guildhall-grant': 'TEST-ONLY-not-a-grant-bbbbbbbbbbbbbbbbbbbbbbbb' }
	for (let i = 0; i < 5; i++) assert.equal((await hit(V4, '/api/sessions', { headers: bad })).status, 401)
	assert.equal((await post(V4, '/api/look', { id: 'tidepool' }, owner)).status, 429)
})

test('approving needs the control password', async () => {
	const { id } = JSON.parse((await post(V4, '/api/grant/request', {})).text)
	assert.equal((await post(V4, '/api/grant/approve', { id })).status, 401)
	assert.equal((await post(V4, '/api/grant/approve', { id }, { 'x-guildhall-control': 'TEST-ONLY-wrong-password' })).status, 401)
	assert.equal(JSON.parse((await hit(V4, `/api/grant/request?id=${id}`)).text).state, 'pending')
})

test('control off: nobody may ask, and a grant stops working at once', async () => {
	const { token } = await granted()
	on = false
	assert.equal((await post(V4, '/api/grant/request', {})).status, 403)
	assert.equal((await hit(V4, '/api/sessions', { headers: { 'x-guildhall-grant': token } })).status, 401)
	assert.equal((await post(V4, '/api/look', { id: 'tidepool' }, { 'x-guildhall-grant': token })).status, 403)
})

/** A raw request, for the headers fetch will not let a caller set (Host). */
function raw(method: string, p: string, headers: Record<string, string>, body = ''): Promise<{ status: number; text: string }> {
	return new Promise((resolve, reject) => {
		const r = http.request({ host: '127.0.0.1', port, method, path: p, headers }, (res) => {
			let t = ''
			res.on('data', (d) => (t += d))
			res.on('end', () => resolve({ status: res.statusCode ?? 0, text: t }))
		})
		r.on('error', reject)
		r.end(body)
	})
}

test('a web page cannot ask for control, nor read the answer', async () => {
	const fromPage = await post(V4, '/api/grant/request', {}, { origin: 'https://evil.example' })
	assert.equal(fromPage.status, 403, fromPage.text)
	const form = await hit(V4, '/api/grant/request', { method: 'POST', body: 'label=x', headers: { 'content-type': 'text/plain' } })
	assert.equal(form.status, 403, 'a POST a page can send without a preflight')
	const rebound = await raw('POST', '/api/grant/request', { host: 'evil.example:80', 'content-type': 'application/json' }, '{}')
	assert.equal(rebound.status, 403, `a DNS-rebinding page's Host: ${rebound.text}`)
	assert.equal(events.length, 0, 'nothing was announced')
	// a real request, then the same refusals on its poll
	const { id } = JSON.parse((await post(V4, '/api/grant/request', {})).text)
	assert.equal((await hit(V4, `/api/grant/request?id=${id}`, { headers: { origin: 'https://evil.example' } })).status, 403)
	assert.equal((await raw('GET', `/api/grant/request?id=${id}`, { host: 'evil.example' })).status, 403)
	assert.equal((await raw('GET', `/api/grant/request?id=${id}`, { host: `localhost:${port}` })).status, 200)
})

test('which Host names this machine', () => {
	for (const h of ['127.0.0.1:4319', 'localhost', '[::1]:4319', 'pc', 'PC:4319', 'pc.tail1234.ts.net:4319', '100.64.0.5:4319']) assert.equal(ourHost(h, 'PC', '100.64.0.5'), true, h) // allow-personal: synthetic CGNAT address
	for (const h of ['', 'evil.example', 'pc.evil.example', 'other.tail1234.ts.net', '100.64.0.6', '192.168.1.5']) assert.equal(ourHost(h, 'PC', '100.64.0.5'), false, h) // allow-personal: synthetic CGNAT addresses
})

test('approving without a duration gives an hour, not what was asked for', async () => {
	const { id } = JSON.parse((await post(V4, '/api/grant/request', { minutes: 480 })).text)
	const r = JSON.parse((await post(V4, '/api/grant/approve', { id }, owner)).text)
	assert.ok(r.expires <= Date.now() + 60 * 60_000 && r.expires > Date.now() + 59 * 60_000, String(r.expires - Date.now()))
})

test('switching control off ends every grant, so switching it back on does not revive one', async () => {
	const { token } = await granted()
	on = false
	await hit(V4, '/api/sessions')
	on = true
	assert.equal((await hit(V4, '/api/sessions', { headers: { 'x-guildhall-grant': token } })).status, 401)
})

test('projects and closed check the lockout first, like every control route', async () => {
	const bad = { 'x-guildhall-grant': 'TEST-ONLY-not-a-grant-cccccccccccccccccccccccc' }
	for (let i = 0; i < 5; i++) await post(V4, '/api/look', { id: 'tidepool' }, bad)
	for (const p of ['/api/projects', '/api/closed']) {
		const r = await hit(V4, p, { headers: owner })
		assert.equal(r.status, 429, `${p}: ${r.text}`)
	}
})

test('a new control password ends every grant', async () => {
	const { token } = await granted()
	setControlPass('TEST-ONLY-grants-changed-passphrase') // allow-secret: a test fixture
	try {
		assert.equal((await hit(V4, '/api/sessions', { headers: { 'x-guildhall-grant': token } })).status, 401)
	} finally {
		setControlPass(PASS)
	}
})

test('a view-only browser is told how many computers are asking, and nothing else; the demo is told nothing', async () => {
	const view = { cookie: `gh_sid=${issue()}` }
	// The demo server above: its room is shown to strangers, so no count, even with one waiting.
	assert.equal((await post(V4, '/api/grant/request', { label: 'studio' })).status, 200)
	assert.ok(!('grantsWaiting' in JSON.parse((await hit(V4, '/api/sessions', { headers: view })).text)))

	const real = createServer({ port: 0, host: '127.0.0.1', demo: false, control: () => on, onSend: () => {} })
	await new Promise<void>((r) => real.listen(0, '127.0.0.1', () => r()))
	after(() => real.close())
	const base = `http://127.0.0.1:${(real.address() as { port: number }).port}`
	const seen = async () => JSON.parse((await hit(base, '/api/sessions', { headers: view })).text) as Record<string, unknown>
	// The grants live in this process, so the demo server's waiting request counts here too.
	const body = await seen()
	assert.equal(body.grantsWaiting, 1)
	const text = JSON.stringify(body)
	const [p] = (JSON.parse((await hit(V4, '/api/grants', { headers: owner })).text) as { pending: { id: string; code: string }[] }).pending
	assert.ok(!text.includes(p!.id) && !text.includes('studio'), 'no id or label')
	assert.ok(!text.includes(`"${p!.code}"`), 'no code')
	// Without the view passcode there is no payload at all.
	assert.equal((await hit(base, '/api/sessions')).status, 401)
	// Control off: there can be no requests, so the field is absent rather than a stale count.
	on = false
	assert.ok(!('grantsWaiting' in (await seen())))
})

test('the request rate is limited per address', async () => {
	for (let i = 0; i < 5; i++) assert.equal((await post(V4, '/api/grant/request', {})).status, 200)
	assert.equal((await post(V4, '/api/grant/request', {})).status, 429)
	assert.equal((await post(V6, '/api/grant/request', {})).status, 200)
})
