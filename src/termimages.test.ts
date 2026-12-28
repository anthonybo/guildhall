/** The browser keeps asking for a picture it asked for too early (web/termimages.ts, B-49). */
import assert from 'node:assert/strict'
import test from 'node:test'

const store = { getItem: () => 'TEST-ONLY-password', setItem() {}, removeItem() {} }
Object.assign(globalThis, { sessionStorage: store, localStorage: store })
const { picture } = await import('../web/termimages.ts')
const { term } = await import('../web/termstate.ts')

/** Let the awaits between two timers finish. */
const settle = async () => {
	for (let i = 0; i < 20; i++) await Promise.resolve()
	await new Promise((r) => setImmediate(r))
}

function answers(t: import('node:test').TestContext, status: (n: number) => number) {
	let asked = 0
	t.mock.timers.enable({ apis: ['setTimeout', 'Date'] })
	t.mock.method(globalThis, 'fetch', async () => new Response('TEST-ONLY', { status: status(++asked) }))
	return () => asked
}

test('a picture not found at first is asked for again and drawn, with nobody repainting', async (t) => {
	const asked = answers(t, (n) => (n < 3 ? 404 : 200))
	term.openId = 'TEST-ONLY-late'
	term.lastSig = 'drawn'
	assert.equal(picture('late.png'), null)
	await settle()
	for (const ms of [2000, 4000]) {
		t.mock.timers.tick(ms)
		await settle()
	}
	assert.equal(asked(), 3)
	assert.match(picture('late.png') ?? '', /^blob:/)
	assert.equal(term.lastSig, '', 'the screen was not asked to repaint')
})

test('a refused password is not tried again, and a missing picture not forever', async (t) => {
	let status = 401
	const asked = answers(t, () => status)
	term.openId = 'TEST-ONLY-refused'
	picture('a.png')
	await settle()
	t.mock.timers.tick(50_000)
	await settle()
	picture('a.png')
	assert.equal(asked(), 1)
	status = 404
	picture('b.png')
	for (let i = 0; i < 20; i++) {
		await settle()
		t.mock.timers.tick(40_000)
	}
	assert.equal(asked(), 7, 'six tries for the missing one')
})

test('a session closed while waiting is not asked about', async (t) => {
	const asked = answers(t, () => 404)
	term.openId = 'TEST-ONLY-closed'
	picture('c.png')
	await settle()
	term.openId = null
	t.mock.timers.tick(60_000)
	await settle()
	assert.equal(asked(), 1)
})
