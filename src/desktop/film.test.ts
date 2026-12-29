import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import test, { after } from 'node:test'

// never touch the real settings; set before the imports that read them
process.env.GUILDHALL_CONFIG_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-film-'))

import { issue } from '../auth.ts'
import { setControlPass } from '../controlauth.ts'
import { createServer } from '../serve.ts'
import { theFeed } from '../serve/desktop.ts'
import { FilmClock, type Packet, Unpacker } from '../../web/filmclock.ts'
import type { Frame } from './feed.ts'
import { BEAT, FILM_MS, NOTE, PICTURE, SLOW, film, packet, pause } from './film.ts'

const PASS = 'TEST-ONLY-not-a-real-passphrase' // allow-secret: a test fixture, and it says so
setControlPass(PASS)

const picture = (n: number): Frame => ({ ok: true, jpeg: Buffer.from(`picture ${n}`), tag: `"${n}"` })

/** Runs a film on a clock of its own; `grab` gets the time and may move it. */
async function play(grab: (t: number) => Frame, o: { fps?: number; until?: number; grabMs?: number } = {}) {
	let t = 0
	const looks: number[] = []
	const sent: (Packet & { t: number })[] = []
	const bytes = new Unpacker()
	await film({
		grab: async () => {
			looks.push(t)
			const f = grab(t)
			t += o.grabMs ?? 20
			return f
		},
		send: async (b) => void sent.push(...bytes.push(b).map((p) => ({ ...p, t }))),
		alive: () => t < (o.until ?? 2_000),
		fps: o.fps ?? 25,
		now: () => t,
		wait: async (ms) => void (t += ms),
	})
	return { looks, sent, t }
}

test('film: a moving screen goes out at the rate asked for, each picture with its time', async () => {
	let n = 0
	const { sent } = await play(() => picture(n++))
	assert.equal(sent.length, 50, '25 a second for 2 seconds')
	assert.ok(sent.every((p) => p.kind === PICTURE))
	assert.deepEqual(
		sent.slice(0, 3).map((p) => p.at),
		[0, 40, 80],
	)
	assert.equal(Buffer.from(sent[7].body).toString(), 'picture 7')
})

test('film: a still screen is sent once, then only a sign of life, and is looked at less often', async () => {
	const { sent, looks } = await play(() => picture(1), { until: 20_000 })
	assert.equal(sent.filter((p) => p.kind === PICTURE).length, 1)
	const beats = sent.filter((p) => p.kind === BEAT)
	assert.ok(beats.length >= 12, `${beats.length} signs of life in 20 s`)
	assert.ok(looks.filter((t) => t >= 10_000).length <= 21, 'at most two looks a second in the end')
	assert.equal(pause(0, 40), 40)
	assert.equal(pause(1_000, 1_000), 1_000, 'never faster than asked')
})

test('film: no picture says why, once a second, and the next picture is sent even if it is the last one again', async () => {
	const { sent } = await play((t) => (t > 500 && t < 1_700 ? { ok: false, why: 'locked' } : picture(1)), { until: 3_000 })
	assert.deepEqual(
		sent.map((p) => p.kind).filter((k) => k !== BEAT),
		[PICTURE, NOTE, NOTE, PICTURE],
	)
	assert.equal(Buffer.from(sent.find((p) => p.kind === NOTE)!.body).toString(), 'locked')
})

test('film: it ends by itself within a minute, so a changed password counts', async () => {
	let n = 0
	const { t } = await play(() => picture(n++), { until: Infinity })
	assert.ok(t >= FILM_MS && t < FILM_MS + 100, String(t))
})

test('film: a line that cannot carry the pictures is said so, and a quick one never is', async () => {
	for (const [leaves, slow] of [
		[200, true],
		[5, false],
	] as const) {
		let t = 0
		let n = 0
		const kinds: number[] = []
		await film({
			grab: async () => ((t += 20), picture(n++)),
			send: async (b) => {
				kinds.push(b[12])
				t += b.length > 13 ? leaves : 0
			},
			alive: () => t < 7_000,
			fps: 25,
			now: () => t,
			wait: async (ms) => void (t += ms),
		})
		assert.equal(kinds.includes(SLOW), slow, `${leaves} ms a picture`)
	}
})

test('film: packets are put together from chunks that end anywhere', () => {
	const big = Buffer.alloc(300_000, 7)
	const all = Buffer.concat([packet(PICTURE, 1_767_000_000_123, Buffer.from('one')), packet(BEAT, 2), packet(PICTURE, 3, big)])
	for (const size of [13, 1_000, all.length]) {
		const u = new Unpacker()
		const got: Packet[] = []
		for (let i = 0; i < all.length; i += size) got.push(...u.push(all.subarray(i, i + size)))
		assert.deepEqual(
			got.map((p) => [p.kind, p.at, p.body.length]),
			[
				[PICTURE, 1_767_000_000_123, 3],
				[BEAT, 2, 0],
				[PICTURE, 3, 300_000],
			],
		)
		assert.ok(Buffer.from(got[2].body).equals(big))
	}
	const u = new Unpacker()
	const got = [...all.subarray(0, 29)].flatMap((b) => u.push(Uint8Array.of(b)))
	assert.equal(got.length, 2)
	assert.equal(Buffer.from(got[0].body).toString(), 'one')
})

test('film: pictures that land in bunches are due at the pace they were taken', () => {
	const c = new FilmClock()
	// Taken every 40 ms on a clock 5 s ahead of ours, landing three at a time.
	const taken = Array.from({ length: 60 }, (_, i) => i * 40)
	for (const at of taken) c.came(at + 5_000, Math.ceil((at + 1) / 120) * 120 + 10)
	const shownAt = (at: number) => at + 5_000 - c.due(0)
	assert.equal(shownAt(taken[31]) - shownAt(taken[30]), 40)
	const landed = Math.ceil((taken[59] + 1) / 120) * 120 + 10
	assert.ok(shownAt(taken[57]) >= landed, 'the first of a bunch waits for its turn rather than being late for it')
	assert.ok(!c.overloaded)
})

test('film: a line that falls further and further behind is told apart from one late picture', () => {
	const c = new FilmClock()
	for (let i = 0; i < 20; i++) c.came(i * 40, i * 40 + 30)
	c.came(800, 2_000)
	assert.ok(!c.overloaded, 'one late picture')
	for (let i = 21; i < 21 + 14; i++) c.came(i * 40, i * 40 + 900)
	assert.ok(c.overloaded)
	c.came(1_400, 1_430)
	assert.ok(!c.overloaded, 'caught up')
})

/** Speaks the capture helper's protocol: every grab is a new picture. */
const HELPER = `
let n = 0
const reply = (type, body) => { const h = Buffer.alloc(5); h[0] = type.charCodeAt(0); h.writeInt32LE(body.length, 1); process.stdout.write(Buffer.concat([h, body])) }
require('node:readline').createInterface({ input: process.stdin }).on('line', (l) => reply('I', Buffer.from(l.trim() + ' #' + n++))).on('close', () => process.exit(0))
`

test('film: the route streams behind the control gate, and ends when control is switched off', async () => {
	const helper = path.join(process.env.GUILDHALL_CONFIG_DIR!, 'helper.cjs')
	fs.writeFileSync(helper, HELPER)
	process.env.GUILDHALL_DESKTOP_HELPER = helper
	let on = true
	const srv = createServer({ port: 0, host: '127.0.0.1', demo: true, control: () => on, onSend: () => {} })
	await new Promise<void>((r) => void srv.listen(0, '127.0.0.1', () => r()))
	after(() => {
		srv.closeAllConnections()
		srv.close()
		theFeed().stop()
	})
	const base = `http://127.0.0.1:${(srv.address() as { port: number }).port}/api/desktop/stream`
	const cookie = `gh_sid=${issue()}`
	const headers = { cookie, 'x-guildhall-control': PASS }

	assert.equal((await fetch(base, { headers: { cookie } })).status, 401, 'the view passcode alone does not show the desktop')
	assert.equal((await fetch(`${base}?screen=99`, { headers })).status, 400)

	const res = await fetch(`${base}?screen=1&w=700&fps=30`, { headers })
	assert.equal(res.status, 200)
	const reader = res.body!.getReader()
	const bytes = new Unpacker()
	const got: Packet[] = []
	while (got.length < 8) got.push(...bytes.push((await reader.read()).value!))
	assert.ok(got.every((p) => p.kind === PICTURE))
	const said = got.map((p) => Buffer.from(p.body).toString())
	assert.match(said[0], /^grab 1 800 60 #\d+$/)
	assert.equal(new Set(said).size, said.length, 'every picture is a new one')
	// The single pictures' cap (MIN_GAP_MS) would take 2.1 s for these eight; 30 a second takes 0.25.
	assert.ok(got[7].at - got[0].at < 1_500, `eight pictures took ${got[7].at - got[0].at} ms`)

	const zoomed = await fetch(`${base}?screen=1&w=700&crop=0,0,5000,5000`, { headers })
	assert.equal(zoomed.headers.get('x-desktop-crop'), '0,0,5000,5000')
	const part = new Unpacker().push((await zoomed.body!.getReader().read()).value!)
	assert.match(Buffer.from(part[0].body).toString(), /^grab 1 800 85 h 0 0 5000 5000 #/, 'a zoomed viewer gets a film of the part')
	assert.equal((await fetch(`${base}?crop=9000,0,5000,5000`, { headers })).status, 400)

	on = false
	let ended = false
	for (let i = 0; i < 50 && !ended; i++) ended = (await reader.read()).done
	assert.ok(ended, 'it goes on although control is off')
})
