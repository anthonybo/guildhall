import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { test } from 'node:test'
import { Feed, IDLE_MS, MIN_GAP_MS, type Helper, parseCrop, stepWidth } from './feed.ts'

const frame = (type: string, body = Buffer.alloc(0)) => {
	const head = Buffer.alloc(5)
	head[0] = type.charCodeAt(0)
	head.writeInt32LE(body.length, 1)
	return Buffer.concat([head, body])
}

/** A stand-in for Capture.exe: answers each line with `answer(line)`, split in two
 *  chunks so the feed has to reassemble a reply the way a real pipe delivers it. */
function fake(answer: (line: string) => Buffer) {
	const out = new EventEmitter()
	const life = new EventEmitter()
	const h = {
		lines: [] as string[],
		ended: false,
		killed: false,
		stdin: {
			write(s: string) {
				h.lines.push(s.trim())
				const b = answer(s.trim())
				setImmediate(() => {
					out.emit('data', b.subarray(0, 3))
					out.emit('data', b.subarray(3))
				})
			},
			end() {
				h.ended = true
			},
		},
		stdout: { on: (ev: 'data', f: (b: Buffer) => void) => out.on(ev, f) },
		on: (ev: 'exit', f: () => void) => life.on(ev, f),
		kill() {
			h.killed = true
		},
		exit: () => life.emit('exit'),
	}
	return h
}

test('desktop: nothing starts until someone looks, and one start serves a burst of requests', async () => {
	let starts = 0
	const h = fake(() => frame('I', Buffer.from('jpeg')))
	const feed = new Feed(async () => (starts++, h as unknown as Helper))
	assert.equal(starts, 0, 'constructing the feed must not start a capture')
	const [a, b] = await Promise.all([feed.frame(0, 640), feed.frame(0, 640)])
	assert.equal(starts, 1)
	assert.equal(h.lines.length, 1, 'two viewers of one screen share one capture')
	assert.ok(a.ok && b.ok && a.tag === b.tag)
	assert.equal(a.ok && a.jpeg.toString(), 'jpeg', 'a reply split across reads is reassembled')
	feed.stop()
})

test('desktop: an unchanged screen keeps its tag, so the browser gets a 304', async () => {
	let n = 0
	const h = fake(() => (n++ === 0 ? frame('I', Buffer.from('one')) : frame('S')))
	let t = 0
	const feed = new Feed(async () => h as unknown as Helper, () => t)
	const first = await feed.frame(0, 640)
	t += MIN_GAP_MS + 1
	const again = await feed.frame(0, 640)
	assert.ok(first.ok && again.ok)
	assert.equal(again.tag, first.tag)
	assert.equal(h.lines.length, 2)
	feed.stop()
})

test('desktop: unlocked with nothing changed, the picture from before the lock is back', async () => {
	let t = 0
	// The helper compares with the last picture it made, which was before the lock.
	const answers = [frame('I', Buffer.from('one')), frame('E', Buffer.from('locked')), frame('E', Buffer.from('locked')), frame('S'), frame('S')]
	const h = fake(() => answers.shift()!)
	const feed = new Feed(async () => h as unknown as Helper, () => (t += 1_000))
	const got = []
	for (let i = 0; i < 5; i++) got.push(await feed.frame(0, 640))
	assert.deepEqual(got.map((f) => (f.ok ? f.jpeg.toString() : f.why)), ['one', 'locked', 'locked', 'one', 'one'])
	feed.stop()
})

test('desktop: captures are capped per screen however often it is asked', async () => {
	const h = fake(() => frame('I', Buffer.from('x')))
	let t = 0
	const feed = new Feed(async () => h as unknown as Helper, () => t)
	await feed.frame(1, 640)
	t += MIN_GAP_MS - 1
	await feed.frame(1, 640)
	assert.equal(h.lines.length, 1, 'inside the gap the last picture is reused')
	await feed.frame(2, 640)
	assert.equal(h.lines.length, 2, 'another screen is its own picture')
	feed.stop()
})

test('desktop: the helper is stopped once nobody has asked for a while', async (t) => {
	t.mock.timers.enable({ apis: ['setTimeout'] })
	const h = fake(() => frame('I', Buffer.from('x')))
	const feed = new Feed(async () => h as unknown as Helper)
	const p = feed.frame(0, 640)
	// let the async start and the fake's setImmediate reply run
	for (let i = 0; i < 5; i++) await new Promise((r) => setImmediate(r))
	await p
	assert.ok(feed.running)
	t.mock.timers.tick(IDLE_MS - 1)
	assert.ok(feed.running && !h.ended, 'not before the idle time')
	t.mock.timers.tick(2)
	assert.ok(!feed.running && h.ended, 'stdin closed: the helper exits')
	t.mock.timers.tick(2_000)
	assert.ok(h.killed, 'and is killed if it did not')
})

test('desktop: a helper that dies fails what it owed, and the next look starts a new one', async () => {
	const helpers: ReturnType<typeof fake>[] = []
	const feed = new Feed(async () => {
		const h = fake((line) => (line === 'screens' ? frame('J', Buffer.from('[{"i":0,"x":0,"y":0,"w":10,"h":10,"primary":true}]')) : Buffer.alloc(0)))
		helpers.push(h)
		return h as unknown as Helper
	})
	const hung = feed.frame(0, 640)
	for (let i = 0; i < 5; i++) await new Promise((r) => setImmediate(r))
	helpers[0].exit()
	const r = await hung
	assert.equal(r.ok, false)
	const list = await feed.screens()
	assert.equal(helpers.length, 2)
	assert.deepEqual(list, [{ i: 0, x: 0, y: 0, w: 10, h: 10, primary: true }])
	feed.stop()
})

test('desktop: a computer without a helper says why instead of failing silently', async () => {
	const feed = new Feed(async () => 'not on this computer yet')
	const r = await feed.frame(0, 640)
	assert.deepEqual(r, { ok: false, why: 'not on this computer yet' })
	assert.equal(await feed.screens(), 'not on this computer yet')
})

test('desktop: a JSON command answers its value, and an E answer is the reason', async () => {
	const h = fake((line) => (line === 'procs' ? frame('J', Buffer.from('[{"pid":5,"name":"game"}]')) : frame('E', Buffer.from('Windows refused'))))
	const feed = new Feed(async () => h as unknown as Helper)
	assert.deepEqual(await feed.json('procs'), { ok: true, value: [{ pid: 5, name: 'game' }] })
	assert.deepEqual(await feed.json('kill 5 game'), { ok: false, why: 'Windows refused' })
	feed.stop()
})

test('desktop: widths come in steps, within sane bounds', () => {
	assert.equal(stepWidth(641), 800)
	assert.equal(stepWidth(10), 320)
	assert.equal(stepWidth(99999), 3840)
	assert.equal(stepWidth(Number.NaN), 960)
})

test('desktop: a part of a screen is its own picture, and old parts are let go', async () => {
	const h = fake(() => frame('I', Buffer.from('x')))
	const feed = new Feed(async () => h as unknown as Helper, () => 0)
	await feed.frame(2, 1440)
	const at = (x: number) => feed.frame(2, 1440, { x, y: 0, w: 2500, h: 2500 })
	await at(0)
	assert.deepEqual(h.lines, ['grab 2 1440 70', 'grab 2 1440 85 h 0 0 2500 2500'])
	for (const x of [1, 2, 3, 4]) await at(x)
	await at(4)
	assert.equal(h.lines.length, 6, 'the newest part is still kept')
	await at(0)
	assert.equal(h.lines.length, 7, 'the oldest was let go')
	await feed.frame(2, 1440)
	assert.equal(h.lines.length, 7, 'whole screens are not')
	feed.stop()
})

test('desktop: only a real part of a screen is accepted', () => {
	assert.deepEqual(parseCrop('2500,0,5000,10000'), { x: 2500, y: 0, w: 5000, h: 10_000 })
	for (const bad of ['', '1,2,3', '0,0,0,5', '9000,0,1001,5', '-1,0,5,5', '0,0,5,5 kill', '1.5,0,5,5']) assert.equal(parseCrop(bad), undefined, bad)
})
