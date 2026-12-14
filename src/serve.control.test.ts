/**
 * The control surface, which is the only part of this program that can change
 * anything outside itself. Everything here is a refusal test.
 */
import assert from 'node:assert/strict'
import test, { after } from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

// never touch the real passcode or token; set before the imports that read it
process.env.GUILDHALL_CONFIG_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-serve-control-'))
process.env.GUILDHALL_UPLOAD_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-serve-upload-'))
/**
 * These tests are about the guards — control off, the password, which session — and the
 * screen, click and fit routes ask whether cmux is reachable before the password. On a Mac
 * the suite normally runs inside cmux, which hands every process CMUX_SOCKET_CAPABILITY and
 * so passes that check; Windows has no cmux, so every guard there read as a 503 instead. The
 * same variable gives Windows the Mac's path through the guards. Nothing can be typed: with
 * no cmux binary every real call fails to spawn.
 */
const WIN = process.platform === 'win32'
if (WIN) process.env.CMUX_SOCKET_CAPABILITY ??= 'TEST-ONLY-no-cmux-on-windows'

/** The smallest thing that starts like a PNG: the signature and an IHDR header. */
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52])

import { createServer, screenTag } from './serve.ts'
import { inputBox } from './ask.ts'
import { resetControlThrottle, setControlPass } from './controlauth.ts'
import { claim, finish, resetOnce } from './once.ts'

// Named so it can never be mistaken for a real one, and so nobody has to wonder
// whether a password is in this repository. The old value read like a plausible
// passphrase, and when a stray script wrote it into the live config the question
// "is my password on GitHub" became reasonable to ask. A fixture should be
// obviously a fixture.
const PASS = 'TEST-ONLY-not-a-real-passphrase' // allow-secret: a test fixture, and it says so
setControlPass(PASS)
import { issue } from './auth.ts'

/** A server on a random port, with control armed unless the test says otherwise. */
async function boot(control = true) {
	let on = control
	const srv = createServer({ port: 0, host: '127.0.0.1', demo: true, control: () => on, onSend: () => {} })
	await new Promise<void>((r) => {
		srv.listen(0, '127.0.0.1', () => r())
	})
	const port = (srv.address() as { port: number }).port
	const cookie = `gh_sid=${issue()}`
	const hit = async (p: string, init: RequestInit = {}) => {
		const res = await fetch(`http://127.0.0.1:${port}${p}`, { ...init, headers: { cookie, ...(init.headers ?? {}) }, redirect: 'manual' })
		return { status: res.status, text: await res.text() }
	}
	// Closed on the way out even if a test throws.
	//
	// Every test here calls `srv.close()` as its last line, so an assertion that
	// fails skips it and leaves an open HTTP server holding the event loop. The
	// suite then HANGS instead of reporting, which is exactly what happened when a
	// guard was removed and this file's expectations went stale: 45 seconds of
	// nothing rather than one red line naming the test.
	after(() => srv.close())
	return { hit, srv, set: (v: boolean) => (on = v) }
}

test('the view passcode does not buy the right to type', () => {
	// A device trusted to watch has not thereby been trusted to run commands here.
	// The cookie below is a fully valid VIEW session in every one of these calls.
	return boot().then(async ({ hit, srv }) => {
		for (const [what, r] of [
			['screen', await hit('/api/screen?id=tidepool')],
			['send', await hit('/api/send', { method: 'POST', body: '{"id":"tidepool","text":"hi"}' })],
			['upload', await hit('/api/upload', { method: 'POST', body: PNG })],
			['click', await hit('/api/click', { method: 'POST', body: '{"id":"tidepool","pane":"x","row":0,"col":0}' })],
			['fit', await hit('/api/fit', { method: 'POST', body: '{"id":"tidepool","on":true,"cols":180,"rows":50}' })],
		] as const) {
			assert.equal(r.status, 401, `${what} allowed a view-only session through: ${r.text}`)
		}
		srv.close()
	})
})

test('a new character needs the control password, and is given to a live session only', () =>
	boot().then(async ({ hit, srv }) => {
		resetControlThrottle()
		const view = await hit('/api/look', { method: 'POST', body: '{"id":"tidepool"}' })
		assert.equal(view.status, 401, `a view-only session changed a look: ${view.text}`)
		resetControlThrottle()
		const ok = await hit('/api/look', { method: 'POST', body: '{"id":"tidepool"}', headers: { 'x-guildhall-control': PASS } })
		assert.equal(ok.status, 200, ok.text)
		const look = JSON.parse(ok.text)
		assert.ok(Number.isInteger(look.palette) && Number.isInteger(look.hueShift), ok.text)
		const gone = await hit('/api/look', { method: 'POST', body: '{"id":"nobody"}', headers: { 'x-guildhall-control': PASS } })
		assert.equal(gone.status, 404)
		srv.close()
	}))

test('a wrong control token is refused', () =>
	boot().then(async ({ hit, srv }) => {
		// The test above makes five refused attempts, which is exactly the throttle's limit.
		resetControlThrottle()
		const r = await hit('/api/screen?id=tidepool', { headers: { 'x-guildhall-control': 'deadbeef'.repeat(4) } })
		assert.equal(r.status, 401)
		srv.close()
	}))

test('switching control off closes it immediately, token or not', () =>
	boot(true).then(async ({ hit, srv, set }) => {
		resetControlThrottle()
		const token = PASS
		set(false)
		// read at call time rather than captured at construction: turning it off in
		// the running app has to take effect now, not at the next restart
		for (const r of [
			await hit('/api/screen?id=tidepool', { headers: { 'x-guildhall-control': token } }),
			await hit('/api/send', { method: 'POST', body: '{"id":"tidepool","text":"hi"}', headers: { 'x-guildhall-control': token } }),
			await hit('/api/upload', { method: 'POST', body: PNG, headers: { 'x-guildhall-control': token } }),
			await hit('/api/click', { method: 'POST', body: '{"id":"tidepool","row":0,"col":0}', headers: { 'x-guildhall-control': token } }),
			await hit('/api/fit', { method: 'POST', body: '{"id":"tidepool","on":true,"cols":180,"rows":50}', headers: { 'x-guildhall-control': token } }),
		]) {
			assert.equal(r.status, 403, `still reachable with control off: ${r.text}`)
			assert.match(r.text, /control is off/)
		}
		srv.close()
	}))

test('an uploaded image is saved privately and its path handed back; anything else is refused', () =>
	boot().then(async ({ hit, srv }) => {
		resetControlThrottle()
		const ok = await hit('/api/upload', { method: 'POST', body: PNG, headers: { 'x-guildhall-control': PASS } })
		assert.equal(ok.status, 200, ok.text)
		const saved = JSON.parse(ok.text).path as string
		assert.equal(path.dirname(saved), process.env.GUILDHALL_UPLOAD_DIR)
		assert.deepEqual(fs.readFileSync(saved), Buffer.from(PNG))
		// No POSIX modes on Windows; the upload directory under the profile is what is private.
		if (!WIN) assert.equal(fs.statSync(saved).mode & 0o777, 0o600)
		// Text dressed up as an image by its header is still text.
		const fake = await hit('/api/upload', { method: 'POST', body: 'echo hi', headers: { 'x-guildhall-control': PASS, 'content-type': 'image/png' } })
		assert.equal(fake.status, 400, fake.text)
		srv.close()
	}))

test('a session with no cmux workspace cannot be typed into', () =>
	boot().then(async ({ hit, srv }) => {
		// The demo office has no cmux tabs, so this is the real "there is nothing to
		// address" path. Refusing is the point: without a workspace UUID the only
		// alternative is guessing, and a wrong guess types into another project.
		const r = await hit('/api/send', { method: 'POST', body: '{"id":"tidepool","text":"hi"}', headers: { 'x-guildhall-control': PASS } })
		assert.equal(r.status, 404)
		assert.match(r.text, /not in a cmux tab/)
		srv.close()
	}))

test('answering a prompt from away is allowed, and only through the four keys', () =>
	boot().then(async ({ hit, srv }) => {
		resetControlThrottle()
		// This used to assert a 409: a guard refused any send to a session whose
		// `waitingFor` looked like a permission request. That guard was removed
		// because it could never fire — `waitingFor` is not a field Claude Code
		// writes, and was absent from all thirteen live registry entries on this
		// machine. Answering prompts is now deliberate; see `/api/key`.
		//
		// What still holds is the shape of the key route: four keys and no more, so
		// it cannot be used to type a command into a shell sitting at a prompt.
		for (const key of ['y', 'a', 'ctrl+c', '1', 'tab', 'q']) {
			const r = await hit('/api/key', { method: 'POST', body: JSON.stringify({ id: 'lanternfish', key }), headers: { 'x-guildhall-control': PASS } })
			assert.notEqual(r.status, 200, `"${key}" was accepted: ${r.text}`)
		}
		srv.close()
	}))

test('a plain question is still answerable from away', () =>
	boot().then(async ({ hit, srv }) => {
		resetControlThrottle()
		// The refusal above must not swallow the feature. This session is blocked on
		// a question rather than a permission decision, so it gets as far as the
		// workspace lookup — the demo office has no cmux tabs — rather than a 409.
		const r = await hit('/api/send', { method: 'POST', body: '{"id":"orchard","text":"1"}', headers: { 'x-guildhall-control': PASS } })
		assert.equal(r.status, 404, r.text)
		assert.match(r.text, /not in a cmux tab/)
		srv.close()
	}))

test('everything else is still read-only', () =>
	boot().then(async ({ hit, srv }) => {
		// the guarantee the rest of the server keeps, and the 405 that states it
		for (const p of ['/api/sessions', '/api/stream', '/']) {
			const r = await hit(p, { method: 'DELETE' })
			assert.equal(r.status, 405, `${p} accepted a DELETE`)
			assert.equal(r.text, 'read-only')
		}
		srv.close()
	}))

test('the screen returned is the session asked for, not whatever is focused', async () => {
	// cmux's rpc ignores an unknown parameter rather than rejecting it, so
	// `workspaceId` (camelCase) silently returned the FOCUSED surface for every
	// session. Reading one project while `send` typed into another is the most
	// dangerous shape this feature can take, and a wrong name is invisible without
	// a check like this one.
	const { readGrid } = await import('./terminal/cmux/rpc.ts')
	const fake = '00000000-1111-2222-3333-444444444444'
	const r = await readGrid(fake)
	// no such workspace: it must fail rather than fall back to the focused surface
	if (r.ok) {
		const g = JSON.parse(r.text).render_grid
		assert.ok(!g?.surface_id, `an unknown workspace returned surface ${g?.surface_id} instead of an error`)
	}
})

test('an unchanged screen is fingerprinted the same, and a changed one is not', () => {
	// The trap this is here to hold shut: hashing the reply is the obvious
	// implementation and it would never have matched once. Two reads of a terminal
	// nobody has touched differ in exactly these two counters — measured against a
	// real idle pane, where every field the browser draws from was byte-identical.
	// A conditional request that can never fire looks like a saving and is not one.
	const grid = (extra: Record<string, unknown>, text = 'hello') => JSON.stringify({ render_grid: { rows: 2, columns: 4, styles: [{ id: 1 }], row_spans: [{ row: 0, column: 0, style_id: 1, text }], terminal_foreground: '#fff', terminal_background: '#000', ...extra } })

	const a = grid({ render_revision: 7, terminal_theme_revision: 1204 })
	const b = grid({ render_revision: 8, terminal_theme_revision: 1205 })
	assert.notEqual(a, b, 'the fixture must actually differ, or this proves nothing')
	assert.equal(screenTag(a), screenTag(b), 'cmux bookkeeping counters must not bust the tag')

	// and the part that must never be quietly cached: real output
	assert.notEqual(screenTag(a), screenTag(grid({ render_revision: 7 }, 'goodbye')), 'changed text kept the same tag')
	// a reply that is not the shape we expect is still a reply that must be delivered
	assert.notEqual(screenTag('not json'), screenTag('also not json'))
})

test('a send names the workspace in the one spelling cmux honours', async () => {
	// cmux accepts `workspace_id` and silently IGNORES `workspaceId`, falling back to
	// whatever surface happens to be FOCUSED. That is not theory: driving the rpc by
	// hand with the camelCase key during this investigation typed a test marker into
	// a live session, twice. `readGrid` already carries a test for this; `ask` runs
	// the same rpc and needs the same one, because the blast radius here is larger —
	// this one types, and it presses Enter.
	//
	// The parameters are now built in ONE place, `paneParams`, which every typing and
	// reading call goes through — so that is what is checked, by its output rather than
	// its source, along with ask.ts never building its own.
	const { paneParams } = await import('./terminal/cmux/rpc.ts')
	const ws = '11111111-2222-3333-4444-555555555555'
	const sf = '66666666-7777-8888-9999-AAAAAAAAAAAA'
	assert.deepEqual(paneParams({ workspace: ws }), { workspace_id: ws })
	assert.deepEqual(paneParams({ workspace: ws, surface: sf }), { workspace_id: ws, surface_id: sf })
	assert.equal(paneParams({ workspace: '' }), null)
	assert.equal(paneParams({ workspace: ws, surface: 'surface:3' }), null, 'a malformed pane must refuse, not fall back to the tab')
	const src = await import('node:fs').then((fs) => fs.readFileSync(new URL('./ask.ts', import.meta.url), 'utf8'))
	assert.ok(!/workspace_?[iI]d/.test(src), 'ask.ts must reach cmux through rpcAt, never with hand-built parameters')
})

test('a send to a workspace that does not exist is reported as a failure', { skip: WIN && 'about how cmux rpc reports an error; there is no cmux on Windows' }, async () => {
	// `cmux rpc` prints `Error: not_found: …` AND exits non-zero, so `run` catches it
	// on the exit code. I claimed it exited 0 and started writing a stdout sniffer for
	// it; the reading came from `$?` after a pipe, which is the exit code of `head`.
	// The check stays because the property matters — a send that did not happen must
	// never come back as ok — but nothing here needs to parse the message.
	const { ask } = await import('./ask.ts')
	const r = await ask('00000000-1111-2222-3333-444444444444', 'this must not be reported as sent')
	assert.equal(r.ok, false, 'a send to a workspace that does not exist was reported as ok')
	if (!r.ok) assert.ok(/not.?found|failed|refus/i.test(r.error), `unhelpful error: ${r.error}`)
})

test('the input box is the prompt line, never a submitted message echoed above it', () => {
	// The distinction the whole verify-and-retry rests on. A message that submitted
	// successfully is echoed into the scrollback with the SAME chevron the prompt
	// draws, so "does the text appear on screen" reports every success as stuck —
	// which is exactly what an early test harness did, reporting 3 of 4 failures
	// that were all fine.
	const screen = [
		'  ⏺ working on it',
		'❯ a message that was already sent',
		'  ⏺ done',
		'──────────────────────────────────────────────────────',
		'❯ still being typed',
		'──────────────────────────────────────────────────────',
		'  Opus 5  ⏵⏵ auto mode',
	].join('\n')
	assert.equal(inputBox(screen), 'still being typed')
	assert.ok(!inputBox(screen).includes('already sent'), 'a submitted message must never read as stuck')
})

test('a screen with no prompt rules yields no input box rather than guessing', () => {
	// If the shape is not recognised, `settled` must not conclude the text is
	// sitting unsent — that would send it a second time.
	assert.equal(inputBox('just some output\nand more'), '')
})

/**
 * The transcript endpoint carries MORE than the screen does — a screen is what a
 * session shows now, this is everything it has ever said — so it sits behind the same
 * control token, and every refusal here is checked for the same reasons.
 */
test('the transcript is behind control, and its two failures are told apart', async () => {
	const { hit, srv, set } = await boot(true)
	resetControlThrottle()

	// off means off, token or not
	set(false)
	const off = await hit('/api/transcript?id=tidepool', { headers: { 'x-guildhall-control': PASS } })
	assert.equal(off.status, 403, `readable with control off: ${off.text}`)
	set(true)
	resetControlThrottle()

	// the view passcode alone does not open it
	const noToken = await hit('/api/transcript?id=tidepool')
	assert.equal(noToken.status, 401, `a view-only session read a transcript: ${noToken.text}`)
	resetControlThrottle()

	// a session this machine has never heard of, and a real session with nothing on
	// disk, are DIFFERENT answers — the view says different things about them, and a
	// single "not found" would make a missing transcript look like a bad link
	const unknown = await hit('/api/transcript?id=no-such-session', { headers: { 'x-guildhall-control': PASS } })
	assert.equal(unknown.status, 404)
	assert.match(unknown.text, /no such session/)

	const noFile = await hit('/api/transcript?id=tidepool', { headers: { 'x-guildhall-control': PASS } })
	assert.equal(noFile.status, 404, `a demo session found a transcript: ${noFile.text}`)
	assert.match(noFile.text, /no transcript on disk/)

	srv.close()
})

test('a picture is behind control too, and never a path', async () => {
	// It hands out a file from this machine, so it gets the transcript's guards.
	const { hit, srv, set } = await boot(true)
	resetControlThrottle()
	set(false)
	const off = await hit('/api/image?id=tidepool&name=w.png', { headers: { 'x-guildhall-control': PASS } })
	assert.equal(off.status, 403, `readable with control off: ${off.text}`)
	set(true)
	resetControlThrottle()
	const noToken = await hit('/api/image?id=tidepool&name=w.png')
	assert.equal(noToken.status, 401, `a view-only session fetched a picture: ${noToken.text}`)
	resetControlThrottle()
	// The history's pictures come out of the transcript, so they have its guards too.
	const histNoToken = await hit('/api/history-image?id=tidepool&ref=0:0')
	assert.equal(histNoToken.status, 401, `a view-only session fetched a history picture: ${histNoToken.text}`)
	resetControlThrottle()
	set(false)
	const histOff = await hit('/api/history-image?id=tidepool&ref=0:0', { headers: { 'x-guildhall-control': PASS } })
	assert.equal(histOff.status, 403, `a history picture with control off: ${histOff.text}`)
	set(true)
	resetControlThrottle()
	for (const name of ['../etc/passwd', '/etc/hosts', 'notes.md', '']) {
		const r = await hit(`/api/image?id=tidepool&name=${encodeURIComponent(name)}`, { headers: { 'x-guildhall-control': PASS } })
		assert.equal(r.status, 404, `${JSON.stringify(name)} was served: ${r.text}`)
	}
	srv.close()
})

test('a junk cursor is refused rather than read as "from the end"', async () => {
	// This matters more than it looks. `Number('nonsense')` is NaN, and an undefined
	// cursor means "start at the newest" — so a junk value would quietly restart the
	// paging and hand back the same page forever while the reader scrolled up.
	const { hit, srv } = await boot(true)
	resetControlThrottle()
	const r = await hit('/api/transcript?id=tidepool&before=nonsense', { headers: { 'x-guildhall-control': PASS } })
	assert.equal(r.status, 400, `a junk cursor was accepted: ${r.text}`)
	assert.match(r.text, /bad cursor/)
	srv.close()
})

/**
 * The oldest bug here: "I have to send everything twice".
 *
 * Five fixes are in MISTAKES.md and none held, because none addressed the actual
 * failure: a lost REPLY is indistinguishable from a lost REQUEST, so a send that
 * arrived and could not say so gets retyped by whoever is holding the phone. The fix
 * is a key, and the property is that a key already spent types nothing and repeats
 * its first answer.
 *
 * The mechanism is covered thoroughly in once.test.ts. What is checked HERE is the
 * wiring — that this endpoint consults the store at all, before it looks anything up
 * or sends anything. A demo session has no cmux workspace, so it is refused before
 * delivery and cannot be used to exercise a real send; seeding the key is what makes
 * the short circuit observable.
 */
test('a key that has already been answered short-circuits the whole send path', async () => {
	resetControlThrottle()
	resetOnce()
	let deliveries = 0
	const srv = createServer({ port: 0, host: '127.0.0.1', demo: true, control: () => true, onSend: () => void deliveries++ })
	await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))
	after(() => srv.close())
	const port = (srv.address() as { port: number }).port

	// A key whose send already completed, as it would be after a reply was lost.
	const KEY = 'aaaaaaaa-1111-2222-3333-444444444444'
	assert.equal(claim(KEY), null)
	finish(KEY, { status: 200, body: '{"ok":true,"note":"the first attempt"}' })

	const res = await fetch(`http://127.0.0.1:${port}/api/send`, {
		method: 'POST',
		headers: { cookie: `gh_sid=${issue()}`, 'x-guildhall-control': PASS },
		// A session id that does not exist. If the key were not consulted first this
		// would 404 — so a 200 proves the short circuit happened before the lookup.
		body: JSON.stringify({ id: 'no-such-session-at-all', text: 'the first message of the day', key: KEY }),
	})
	assert.equal(res.status, 200, 'a spent key was not recognised')
	assert.match(await res.text(), /the first attempt/, 'the retry did not get the original answer back')
	assert.equal(deliveries, 0, 'a spent key reached the session again')
	srv.close()
})

test('a second attempt while the first is still in flight is not a second send', async () => {
	resetControlThrottle()
	resetOnce()
	let deliveries = 0
	const srv = createServer({ port: 0, host: '127.0.0.1', demo: true, control: () => true, onSend: () => void deliveries++ })
	await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))
	after(() => srv.close())
	const port = (srv.address() as { port: number }).port

	// Claimed but not finished: the state during a send that is taking a while, which
	// is exactly when an impatient second tap arrives.
	const KEY = 'cccccccc-1111-2222-3333-444444444444'
	assert.equal(claim(KEY), null)

	const res = await fetch(`http://127.0.0.1:${port}/api/send`, {
		method: 'POST',
		headers: { cookie: `gh_sid=${issue()}`, 'x-guildhall-control': PASS },
		body: JSON.stringify({ id: 'tidepool', text: 'sent while the first is in flight', key: KEY }),
	})
	assert.equal(res.status, 202, 'an in-flight duplicate was treated as a new send')
	assert.match(await res.text(), /already sending/)
	assert.equal(deliveries, 0, 'an in-flight duplicate reached the session')
	srv.close()
})
