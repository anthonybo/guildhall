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

process.env.GUILDHALL_CONFIG_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-serve-grants-'))

import { createServer } from './serve.ts'
import { issue } from './auth.ts'
import { resetControlThrottle, setControlPass } from './controlauth.ts'
import { resetGrants } from './grants.ts'
import type { Call, GrantEvent } from './serve/http.ts'
import { actor, controlPasses } from './serve/grants.ts'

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
const post = (base: string, p: string, body: unknown, headers: Record<string, string> = {}) => hit(base, p, { method: 'POST', body: JSON.stringify(body), headers })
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

test('the request rate is limited per address', async () => {
	for (let i = 0; i < 5; i++) assert.equal((await post(V4, '/api/grant/request', {})).status, 200)
	assert.equal((await post(V4, '/api/grant/request', {})).status, 429)
	assert.equal((await post(V6, '/api/grant/request', {})).status, 200)
})
