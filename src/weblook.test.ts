/**
 * The browser's "New character" request (web/look.ts): what it sends, and what it does
 * with each answer. Run without a page — the module touches no DOM, only the shared
 * request helper — with fetch and the two storages stubbed before it is loaded.
 */
import assert from 'node:assert/strict'
import test from 'node:test'

const store = () => {
	const m = new Map<string, string>()
	return { getItem: (k: string) => m.get(k) ?? null, setItem: (k: string, v: string) => void m.set(k, v), removeItem: (k: string) => void m.delete(k) }
}
for (const name of ['localStorage', 'sessionStorage']) Object.defineProperty(globalThis, name, { value: store(), configurable: true })
sessionStorage.setItem('guildhall.control', 'TEST-ONLY-control')

let calls: { url: string; init: RequestInit }[] = []
let reply: { status: number; body: unknown } = { status: 200, body: {} }
globalThis.fetch = (async (url: string, init: RequestInit) => {
	calls.push({ url, init })
	return new Response(JSON.stringify(reply.body), { status: reply.status, headers: { 'content-type': 'application/json' } })
}) as typeof fetch

const { newLook } = await import('../web/look.ts')

const session = () => ({ id: 'abc-123', palette: 2, hueShift: 0 })

test('posts the session id to /api/look with the control password, and wears the answer at once', async () => {
	calls = []
	reply = { status: 200, body: { ok: true, palette: 4, hueShift: 110 } }
	const s = session()
	const r = await newLook(s)
	assert.equal(calls.length, 1)
	assert.equal(calls[0].url, '/api/look')
	assert.equal(calls[0].init.method, 'POST')
	assert.deepEqual(JSON.parse(String(calls[0].init.body)), { id: 'abc-123' })
	assert.equal((calls[0].init.headers as Record<string, string>)['x-guildhall-control'], 'TEST-ONLY-control')
	assert.equal(r.ok, true)
	assert.deepEqual({ palette: s.palette, hueShift: s.hueShift }, { palette: 4, hueShift: 110 })
})

test('a refusal leaves the character alone and says why, once', async () => {
	for (const [status, body, said] of [
		[401, { error: 'wrong control password' }, /wrong control password/],
		[404, { error: 'no such session' }, /has ended/],
		[429, { error: 'too many wrong tries, wait 30s' }, /wait 30s/],
	] as const) {
		calls = []
		reply = { status, body }
		const s = session()
		const r = await newLook(s)
		assert.equal(r.ok, false)
		assert.match(r.text, said)
		assert.deepEqual({ palette: s.palette, hueShift: s.hueShift }, { palette: 2, hueShift: 0 })
		// Never retried: each press is one reroll, and a retry after a lost reply would be a second one.
		assert.equal(calls.length, 1)
	}
})
