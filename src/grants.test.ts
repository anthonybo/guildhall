/**
 * The grant store on its own, with the clock passed in: expiry, address binding, pruning,
 * the rate limit and the duration rounding, none of which a real-time test can reach.
 */
import assert from 'node:assert/strict'
import test, { beforeEach } from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

// The store reads the control password's hash; never the real one.
process.env.GUILDHALL_CONFIG_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-grants-'))

const { ROOM_SEEN_MS, approveFromRoom, approveGrant, clampMinutes, cleanLabel, denyGrant, grantFor, heldCounts, listGrants, onGrantEnd, pollGrant, requestGrant, resetGrants, restartGrants, revokeGrant } =
	await import('./grants.ts')
const { setControlPass } = await import('./controlauth.ts')

/** Synthetic tailnet addresses: the range is what matters, never a real machine. */
const peer = (n: number) => `100.64.0.${n}` // allow-personal: synthetic CGNAT addresses for the binding tests
const MAC = peer(2)
const OTHER = peer(9)
const T0 = 1_000_000_000_000

beforeEach(() => resetGrants())

/** Ask, approve, collect: the token a requester would hold. */
function granted(from = MAC, minutes = 15, now = T0) {
	const r = requestGrant(from, { label: 'the mac', minutes }, now)
	assert.ok(r.ok)
	assert.ok(approveGrant(r.request.id, minutes, now).ok)
	const a = pollGrant(from, r.request.id, now)
	assert.equal(a?.state, 'approved')
	return { id: r.request.id, token: (a as { token: string }).token }
}

test('a grant works only from the address that asked for it', () => {
	const { token } = granted()
	assert.ok(grantFor(MAC, token, T0 + 1000))
	assert.ok(grantFor(`::ffff:${MAC}`, token, T0 + 1000), 'the same address, spelled as IPv4-mapped')
	assert.equal(grantFor(OTHER, token, T0 + 1000), null, 'replayed from another tailnet address')
	assert.equal(grantFor('127.0.0.1', token, T0 + 1000), null)
})

test('a grant stops working when it expires, and is then forgotten', () => {
	const { token } = granted(MAC, 15)
	assert.ok(grantFor(MAC, token, T0 + 15 * 60_000 - 1))
	assert.equal(grantFor(MAC, token, T0 + 15 * 60_000), null)
	assert.equal(listGrants(T0 + 15 * 60_000).active.length, 0)
})

test('a revoked grant is refused', () => {
	const { id, token } = granted()
	assert.ok(revokeGrant(id, T0 + 1))
	assert.equal(grantFor(MAC, token, T0 + 2), null)
})

test('a wrong or absent token is refused', () => {
	granted()
	assert.equal(grantFor(MAC, undefined, T0), null)
	assert.equal(grantFor(MAC, 'x'.repeat(43), T0), null)
	assert.equal(grantFor(MAC, 'x'.repeat(500), T0), null)
})

test('only the address that asked hears the answer, and the token is handed out once', () => {
	const r = requestGrant(MAC, {}, T0)
	assert.ok(r.ok)
	assert.equal(pollGrant(OTHER, r.request.id, T0), null)
	assert.deepEqual(pollGrant(MAC, r.request.id, T0), { state: 'pending', code: r.request.code })
	approveGrant(r.request.id, 60, T0)
	assert.equal(pollGrant(OTHER, r.request.id, T0), null, 'not even after approval')
	assert.equal(pollGrant(MAC, r.request.id, T0)?.state, 'approved')
	assert.equal(pollGrant(MAC, r.request.id, T0), null)
})

test('denied and expired requests say so', () => {
	const a = requestGrant(MAC, {}, T0)
	assert.ok(a.ok)
	assert.ok(denyGrant(a.request.id, T0))
	assert.deepEqual(pollGrant(MAC, a.request.id, T0), { state: 'denied' })
	const b = requestGrant(MAC, {}, T0)
	assert.ok(b.ok)
	assert.deepEqual(pollGrant(MAC, b.request.id, T0 + 15 * 60_000 + 1), { state: 'expired' })
	// and an expired request cannot be approved after the fact
	const c = requestGrant(MAC, {}, T0)
	assert.ok(c.ok)
	assert.equal(approveGrant(c.request.id, 60, T0 + 15 * 60_000 + 1).ok, false)
})

test('only loopback and the tailnet may ask', () => {
	for (const lan of ['192.168.1.5', '10.0.0.2', '8.8.8.8', '100.128.0.1']) {
		const r = requestGrant(lan, {}, T0)
		assert.equal(r.ok, false, lan)
		assert.equal((r as { status: number }).status, 403)
	}
	assert.ok(requestGrant('127.0.0.1', {}, T0).ok)
	assert.ok(requestGrant(`::ffff:${peer(1)}`, {}, T0).ok)
})

test('five requests a minute from one address, then a wait', () => {
	for (let i = 0; i < 5; i++) assert.ok(requestGrant(MAC, {}, T0 + i).ok)
	const sixth = requestGrant(MAC, {}, T0 + 10)
	assert.equal(sixth.ok, false)
	assert.equal((sixth as { status: number }).status, 429)
	assert.ok(requestGrant(OTHER, {}, T0 + 10).ok, 'another address is not held up')
	assert.ok(requestGrant(MAC, {}, T0 + 61_000).ok, 'a minute later it may ask again')
	// one pending request per address: the newer replaced the older
	assert.equal(listGrants(T0 + 61_000).pending.filter((p) => p.from === MAC).length, 1)
})

test('durations round down to 15 min, 1 h or 8 h', () => {
	assert.equal(clampMinutes(undefined), 60)
	assert.equal(clampMinutes('nonsense'), 60)
	assert.equal(clampMinutes(1), 15)
	assert.equal(clampMinutes(15), 15)
	assert.equal(clampMinutes(59), 15)
	assert.equal(clampMinutes(61), 60)
	assert.equal(clampMinutes(480), 480)
	assert.equal(clampMinutes(1e9), 480)
	assert.equal(clampMinutes(-5), 15)
	const r = requestGrant(MAC, { minutes: 100000 }, T0)
	assert.ok(r.ok)
	assert.equal(r.request.minutes, 480)
})

test('a label is a claim made safe for the screen', () => {
	assert.equal(cleanLabel('\x1b[2Jmac\x07 mini'), '2Jmac mini')
	assert.equal(cleanLabel('x'.repeat(100)).length, 40)
	assert.equal(cleanLabel(undefined), '')
})

test('the owner list never carries a token or its hash', () => {
	const { token } = granted()
	requestGrant(OTHER, { label: 'other' }, T0)
	const text = JSON.stringify(listGrants(T0))
	assert.ok(!text.includes(token))
	assert.ok(!/hash|token/.test(text), text)
	const l = listGrants(T0)
	assert.deepEqual(Object.keys(l.pending[0]).sort(), ['ageMs', 'code', 'from', 'id', 'label', 'minutes'])
	assert.deepEqual(Object.keys(l.active[0]).sort(), ['expires', 'from', 'id', 'label'])
})

test('nothing is held after it has run out', () => {
	for (let i = 0; i < 10; i++) requestGrant(peer(100 + i), {}, T0)
	granted(peer(1), 15)
	const r = requestGrant(peer(3), {}, T0)
	assert.ok(r.ok)
	approveGrant(r.request.id, 15, T0) // approved and never collected
	assert.ok(heldCounts().pending > 0 && heldCounts().grants === 2 && heldCounts().asked > 0)
	listGrants(T0 + 17 * 60_000) // past the 15-minute wait and its 1-minute linger
	assert.deepEqual(heldCounts(), { pending: 0, grants: 0, asked: 0 })
})

test('the number of waiting requests is capped', () => {
	let refused = 0
	for (let i = 0; i < 40; i++) if (!requestGrant(peer(100 + i), {}, T0).ok) refused++
	assert.equal(refused, 40 - 16)
})

test('a label cannot carry anything that reads like a code', () => {
	assert.equal(cleanLabel('code 1234 MacBook'), 'code MacBook')
	assert.equal(cleanLabel('1 2 3 4 mini'), 'mini')
	assert.equal(cleanLabel('١٢٣٤ mini'), 'mini', 'other scripts’ digits too')
	assert.equal(cleanLabel('mac2 m1-pro 123'), 'mac2 m1-pro 123', 'short numbers stay')
})

test('the approver picks the duration; left out, it is an hour, whatever was asked', () => {
	const r = requestGrant(MAC, { minutes: 480 }, T0)
	assert.ok(r.ok)
	const a = approveGrant(r.request.id, undefined, T0)
	assert.ok(a.ok)
	assert.equal(a.grant.expires, T0 + 60 * 60_000)
})

test('the room key approves only a lone request that has been on screen a while', () => {
	assert.equal(approveFromRoom(T0).ok, false, 'nothing waiting')
	assert.ok(requestGrant(MAC, {}, T0).ok)
	const early = approveFromRoom(T0 + ROOM_SEEN_MS - 1)
	assert.equal(early.ok, false)
	assert.match((early as { why: string }).why, /new/)
	// a second computer asks: no key may choose between them
	assert.ok(requestGrant(OTHER, {}, T0 + 1000).ok)
	const two = approveFromRoom(T0 + 60_000)
	assert.equal(two.ok, false)
	assert.match((two as { why: string }).why, /more than one computer/)
	resetGrants()
	assert.ok(requestGrant(MAC, {}, T0).ok)
	const ok = approveFromRoom(T0 + ROOM_SEEN_MS)
	assert.ok(ok.ok)
	assert.equal((ok as { grant: { expires: number } }).grant.expires, T0 + ROOM_SEEN_MS + 60 * 60_000)
})

test('a new control password ends every grant and request, and says so', () => {
	setControlPass('TEST-ONLY-grants-first-pass') // allow-secret: a test fixture
	const ends: string[] = []
	onGrantEnd((_g, why) => ends.push(why))
	const { token } = granted()
	assert.ok(requestGrant(OTHER, {}, T0).ok)
	assert.ok(grantFor(MAC, token, T0 + 1))
	setControlPass('TEST-ONLY-grants-second-pass') // allow-secret: a test fixture
	assert.equal(grantFor(MAC, token, T0 + 2), null)
	assert.deepEqual(listGrants(T0 + 2), { pending: [], active: [] })
	assert.deepEqual(ends, ['the control password changed'])
	onGrantEnd(null)
})

test('an expired grant is announced as ended', () => {
	const ends: string[] = []
	onGrantEnd((_g, why) => ends.push(why))
	granted(MAC, 15)
	listGrants(T0 + 15 * 60_000)
	assert.deepEqual(ends, ['expired'])
	onGrantEnd(null)
})

test('an approved grant survives a restart and keeps its expiry', () => {
	// Every restart used to revoke it: approved for eight hours, asked again five times in an
	// afternoon, each time because guildhall was restarted to pick up an update.
	const { token } = granted(MAC, 480)
	restartGrants()
	assert.ok(grantFor(MAC, token, T0 + 60_000), 'still good after a restart')
	assert.equal(grantFor(OTHER, token, T0 + 60_000), null, 'still bound to its address')
	restartGrants()
	assert.equal(grantFor(MAC, token, T0 + 480 * 60_000), null, 'and still ends when it was due to')
})

test('a kept grant is not kept when the password changed, or after it was revoked', () => {
	const a = granted(MAC, 60)
	assert.ok(revokeGrant(a.id, T0))
	restartGrants()
	assert.equal(grantFor(MAC, a.token, T0 + 1000), null, 'revoked stays revoked across a restart')
	const b = granted(MAC, 60)
	restartGrants()
	assert.ok(setControlPass('TEST-ONLY-a different phrase').ok)
	assert.equal(grantFor(MAC, b.token, T0 + 1000), null, 'a new password takes every loan back, even across a restart')
})

test('what is kept on disk cannot be used as a token', () => {
	granted(MAC, 60)
	const dir = process.env.GUILDHALL_CONFIG_DIR!
	const kept = fs.readFileSync(path.join(dir, 'grants-kept.json'), 'utf8')
	const stored = JSON.parse(kept).grants[0].hash as string
	restartGrants()
	assert.equal(grantFor(MAC, stored, T0 + 1000), null, 'the stored hash is not the token')
	if (process.platform !== 'win32') assert.equal(fs.statSync(path.join(dir, 'grants-kept.json')).mode & 0o077, 0, 'private to this user')
})
