/**
 * Phone notifications: what is announced, what is not, and who announces it. See notify.ts.
 *
 * Posts go to a fake ntfy bound to 127.0.0.1, never to a real server, and the config
 * directory is a temp one so nothing here reads or writes the real ntfy-token or room.sock.
 */
import assert from 'node:assert/strict'
import test, { after } from 'node:test'
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import type { Session, State } from './data/types.ts'

const WIN = process.platform === 'win32'
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-notify-'))
process.env.GUILDHALL_CONFIG_DIR = dir
const real = await import('./notify.ts')
const { fileLog, privateHost, roaming, target, token } = real
/** Every notifier a test makes, so `take` can wait for their posts rather than guess. */
const made: InstanceType<typeof real.Notifier>[] = []
class Notifier extends real.Notifier {
	constructor(...a: ConstructorParameters<typeof real.Notifier>) {
		super(...a)
		// Not one given a fake network: some of those never answer, by design.
		if (!a[0].fetch) made.push(this)
	}
}
const { answerLocally, answeringLocally, stopAnswering } = await import('./serve/local.ts')

type Post = { body: Record<string, any>; auth?: string }
const posts: Post[] = []
/**
 * Only POSTs carrying the topic count. Something else on a developer machine probes
 * loopback ports: a bare `GET /` arrived mid-run here and read as a second notification
 * (and, parsed as JSON, as an uncaught error after a test ended).
 */
const ntfy = http.createServer((req, res) => {
	let b = ''
	req.on('data', (d) => (b += d))
	req.on('end', () => {
		res.end('{}')
		if (req.method !== 'POST') return
		try {
			const body = JSON.parse(b)
			if (body.topic === TOPIC) posts.push({ body, auth: req.headers.authorization })
		} catch {}
	})
})
await new Promise<void>((r) => ntfy.listen(0, '127.0.0.1', () => r()))
const URL_ = `http://127.0.0.1:${(ntfy.address() as { port: number }).port}`
const TOPIC = 'TEST-ONLY-topic'
// fetch keeps its connection alive, and close() alone waits for it
after(() => (ntfy.close(), ntfy.closeAllConnections()))

const session = (id: string, state: State, extra: Partial<Session> = {}) =>
	({ id, proj: 'TEST-ONLY-proj', state, doing: 'permission prompt', waitingFor: 'permission prompt', last: 'All tests pass.', ...extra }) as Session

/** A notifier that posts to the fake server and always considers itself elected. */
const make = (o: { on?: boolean; leader?: () => boolean; log?: (l: string) => void; tokenFile?: string } = {}) =>
	new Notifier({
		settings: () => (o.on === false ? null : { url: URL_, topic: TOPIC }),
		leader: o.leader ?? (() => true),
		log: o.log ?? (() => {}),
		tokenFile: o.tokenFile ?? path.join(dir, 'no-token'),
	})

/**
 * A stand-in for the network that records each post and answers with `answer()`. For what
 * the real loopback server cannot do on demand: answer instantly, never answer, or throw.
 */
type Call = { url: string; body: Record<string, any>; init: RequestInit }
const fake = (answer: () => Promise<Response> = async () => new Response('{}')) => {
	const calls: Call[] = []
	const f = (async (url: string, init: RequestInit) => {
		calls.push({ url, init, body: JSON.parse(String(init.body)) })
		return answer()
	}) as unknown as typeof fetch
	return { calls, fetch: f }
}
/** Lets already-settled promise callbacks run. */
const flush = () => new Promise((r) => setImmediate(r))
/** Every session in `ids` goes from working to `state` and holds it past the settling time. */
const settleAll = (n: InstanceType<typeof Notifier>, ids: string[], state: State, from = 0) => {
	n.observe(ids.map((id) => session(id, 'working')), from)
	n.observe(ids.map((id) => session(id, state)), from + 2_000)
	n.observe(ids.map((id) => session(id, state)), from + 10_000)
}

/** Long enough for a fetch to the loopback server to land, or to have clearly not. */
const settle = () => new Promise((r) => setTimeout(r, 250))
/**
 * The posts so far, once none is still on its way. The flat 250 ms alone lost the race at a
 * load average of 150-236 on 12 cores (2026-12-05): the first post landed late, failed its
 * own test and then turned up in the next one, which expected none.
 */
const take = async () => {
	await settle()
	const busy = () => made.some((n) => (n as unknown as { inFlight: number }).inFlight > 0)
	for (let i = 0; i < 400 && busy(); i++) await new Promise((r) => setTimeout(r, 25))
	return posts.splice(0)
}

test('a turn finishing posts once, with the deep link to the session', async () => {
	const n = make()
	n.observe([session('a', 'working')], 0)
	n.observe([session('a', 'done')], 2_000)
	n.observe([session('a', 'done')], 10_000)
	n.observe([session('a', 'done')], 12_000)
	const got = await take()
	assert.equal(got.length, 1)
	assert.equal(got[0].body.click, 'guildhall://session/a')
	assert.equal(got[0].body.title, 'TEST-ONLY-proj')
	assert.equal(got[0].body.topic, TOPIC)
	assert.equal(got[0].body.message, 'All tests pass.')
})

test('nothing is announced for what was already true at startup', async () => {
	const n = make()
	const at = [session('a', 'needs'), session('b', 'done'), session('c', 'error')]
	for (let t = 0; t <= 30_000; t += 2_000) n.observe(at, t)
	assert.equal((await take()).length, 0)
})

test('a session flapping between working and idle is one notification, not several', async () => {
	const n = make()
	// A minute of it — longer than the quiet period after a "done" — so this measures the
	// settling, not the cooldown that would otherwise hide its absence.
	const flap: State[] = Array.from({ length: 30 }, (_, i) => (i % 2 ? (i % 6 === 5 ? 'review' : 'done') : 'working'))
	const seq: State[] = [...flap, 'done', 'done', 'done', 'done', 'done']
	seq.forEach((s, i) => n.observe([session('a', s)], i * 2_000))
	assert.equal((await take()).length, 1)
})

test('needing you outranks finishing, and a session that turns up stuck is announced', async () => {
	const n = make()
	n.observe([session('a', 'working')], 0)
	n.observe([session('a', 'working'), session('b', 'needs', { doing: 'waiting to start' })], 2_000)
	n.observe([session('a', 'needs'), session('b', 'needs', { doing: 'waiting to start' })], 4_000)
	n.observe([session('a', 'needs'), session('b', 'needs', { doing: 'waiting to start' })], 12_000)
	n.observe([session('a', 'working')], 14_000)
	n.observe([session('a', 'done')], 16_000)
	n.observe([session('a', 'done')], 24_000)
	const got = await take()
	const by = (m: string) => got.filter((p) => p.body.message === m)
	assert.equal(got.length, 3)
	assert.equal(by('permission prompt')[0].body.priority, 4)
	assert.equal(by('waiting to start')[0].body.priority, 4)
	assert.equal(by('All tests pass.')[0].body.priority, 3)
	assert.ok(by('permission prompt')[0].body.priority > by('All tests pass.')[0].body.priority)
})

test('turned off, or not the elected process, posts nothing', async () => {
	for (const n of [make({ on: false }), make({ leader: () => false })]) {
		n.observe([session('a', 'working')], 0)
		n.observe([session('a', 'done')], 2_000)
		n.observe([session('a', 'done')], 10_000)
	}
	assert.equal((await take()).length, 0)
})

test('a public host is refused unless allowed, and the reason is logged once', async () => {
	assert.match((target({ url: 'https://ntfy.sh', topic: TOPIC }) as { why: string }).why, /not on this machine/)
	assert.match((target({ url: 'http://ntfy.sh', topic: TOPIC, allowPublicHost: true }) as { why: string }).why, /must be https/)
	assert.deepEqual(target({ url: 'https://ntfy.sh', topic: TOPIC, allowPublicHost: true }), { url: 'https://ntfy.sh/' })
	assert.match((target({ url: 'ftp://127.0.0.1', topic: TOPIC }) as { why: string }).why, /http or https/)
	assert.match((target({ url: 'http://u:p@127.0.0.1', topic: TOPIC }) as { why: string }).why, /password/)
	assert.match((target({ url: 'http://127.0.0.1', topic: 'a b' }) as { why: string }).why, /topic/)
	for (const h of ['127.0.0.1', '100.64.0.1', '10.0.0.2', '192.168.1.5', '[::1]', '[fd7a:115c:a1e0::1]', 'mac-mini', 'mac.TEST-ONLY.ts.net', 'mac.local']) assert.equal(privateHost(h), true, h) // allow-personal: first CGNAT address, not a real machine
	for (const h of ['ntfy.sh', '8.8.8.8', '100.128.0.1', 'example.com', '[2606:4700::1]']) assert.equal(privateHost(h), false, h)
	const logs: string[] = []
	const n = new Notifier({ settings: () => ({ url: 'https://ntfy.sh', topic: TOPIC }), leader: () => true, log: (l) => logs.push(l) })
	n.observe([session('a', 'working'), session('b', 'working')], 0)
	n.observe([session('a', 'needs'), session('b', 'done')], 2_000)
	n.observe([session('a', 'needs'), session('b', 'done')], 10_000)
	n.observe([session('a', 'working'), session('b', 'done')], 12_000)
	n.observe([session('a', 'working'), session('b', 'done')], 19_000)
	n.observe([session('a', 'needs'), session('b', 'done')], 20_000)
	n.observe([session('a', 'needs'), session('b', 'done')], 27_000)
	assert.equal(logs.length, 1)
	assert.equal((await take()).length, 0)
})

test('an unreachable server is logged once, not once per event', async () => {
	const logs: string[] = []
	// A port nothing listens on: bound and closed again.
	const dead = http.createServer()
	await new Promise<void>((r) => dead.listen(0, '127.0.0.1', () => r()))
	const port = (dead.address() as { port: number }).port
	await new Promise((r) => dead.close(r))
	const n = new Notifier({ settings: () => ({ url: `http://127.0.0.1:${port}`, topic: TOPIC }), leader: () => true, log: (l) => logs.push(l) })
	for (let i = 0; i < 4; i++) {
		n.observe([session('a', 'working')], i * 40_000)
		n.observe([session('a', 'working')], i * 40_000 + 8_000)
		n.observe([session('a', 'needs')], i * 40_000 + 10_000)
		n.observe([session('a', 'needs')], i * 40_000 + 20_000)
		await settle()
	}
	assert.equal(logs.length, 1)
	assert.match(logs[0], /could not reach/)
})

test('the access token is sent from a private file, and refused from a readable one', async () => {
	const file = path.join(dir, 'ntfy-token')
	fs.writeFileSync(file, 'TEST-ONLY-token\n', { mode: 0o600 })
	fs.chmodSync(file, 0o600)
	assert.deepEqual(token(file), { token: 'TEST-ONLY-token' })
	const n = make({ tokenFile: file })
	n.observe([session('a', 'working')], 0)
	n.observe([session('a', 'needs')], 10_000)
	n.observe([session('a', 'needs')], 20_000)
	assert.equal((await take())[0].auth, 'Bearer TEST-ONLY-token')
	// Windows has no mode bits to refuse on: the file is private because it lives under the
	// user's profile (see token()). The half above is the one that had been broken there.
	if (WIN) return fs.unlinkSync(file)
	fs.chmodSync(file, 0o644)
	const logs: string[] = []
	const m = make({ tokenFile: file, log: (l) => logs.push(l) })
	m.observe([session('a', 'working')], 0)
	m.observe([session('a', 'needs')], 10_000)
	m.observe([session('a', 'needs')], 20_000)
	assert.equal((await take()).length, 0)
	assert.match(logs[0], /chmod 600/)
	// It sits where the default notifier looks, so a later test would be refused too.
	fs.unlinkSync(file)
})

test('two guildhalls running at once: only the one answering the bar socket posts', async () => {
	// The same scripted transition, run by this process and by a second one at the same
	// time, both electing through the real socket in the same config directory.
	// Written out twice rather than serialized with toString(): the loader rewrites
	// functions, and a helper it injects would not exist in the other process.
	const script = (leader: () => boolean) => {
		const n = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader, log: () => {} })
		n.observe([session('a', 'working')], 0)
		n.observe([session('a', 'done')], 2_000)
		n.observe([session('a', 'done')], 10_000)
	}
	const code = `
		const { answerLocally, answeringLocally } = await import(${JSON.stringify(new URL('./serve/local.ts', import.meta.url).href)})
		const { Notifier } = await import(${JSON.stringify(new URL('./notify.ts', import.meta.url).href)})
		answerLocally(() => '{}')
		await new Promise((r) => setTimeout(r, 600))
		const s = (state) => ({ id: 'a', proj: 'TEST-ONLY-proj', state, last: 'All tests pass.' })
		const n = new Notifier({ settings: () => ({ url: ${JSON.stringify(URL_)}, topic: ${JSON.stringify(TOPIC)} }), leader: answeringLocally, log: () => {} })
		n.observe([s('working')], 0)
		n.observe([s('done')], 2000)
		n.observe([s('done')], 10000)
		await new Promise((r) => setTimeout(r, 600))
		console.log('ran', answeringLocally())
		process.exit(0)
	`
	const child = spawn(process.execPath, ['--import', 'tsx', '--input-type=module', '-e', code], { env: { ...process.env, GUILDHALL_CONFIG_DIR: dir } })
	let out = ''
	child.stdout.on('data', (d) => (out += d))
	child.stderr.on('data', (d) => (out += d))
	const done = new Promise((r) => child.on('exit', r))
	answerLocally(() => '{}')
	await new Promise((r) => setTimeout(r, 600))
	const parentLed = answeringLocally()
	script(answeringLocally)
	await done
	const got = await take()
	assert.match(out, /^ran (true|false)/m, out)
	assert.equal(got.length, 1, `this process led: ${parentLed}; the other said: ${out}`)
	await stopAnswering()
})

test('the session link names the computer it is on, so the phone opens it there', async () => {
	const net = fake()
	const n = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader: () => true, log: () => {}, fetch: net.fetch, computer: () => real.selfComputer('Studio-PC', 4319) })
	settleAll(n, ['a'], 'done')
	await flush()
	assert.equal(net.calls[0]?.body.click, 'guildhall://session/a?computer=studio-pc:4319')
	assert.equal(real.selfComputer('my pc', 4319), '')
})

test('four sessions needing you at once is one summary post, not three posts and a drop', async () => {
	const logs: string[] = []
	const net = fake()
	const n = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader: () => true, log: (l) => logs.push(l), fetch: net.fetch })
	settleAll(n, ['a', 'b', 'c', 'd'], 'needs')
	await flush()
	assert.equal(net.calls.length, 1)
	assert.equal(net.calls[0].body.title, '4 sessions need you')
	assert.equal(net.calls[0].body.priority, 4)
	assert.deepEqual(logs, [])
	// Three fit, so each is its own post with its own link — and the four before did not
	// leave the next poll looking "slow".
	settleAll(n, ['e', 'f', 'g'], 'needs', 20_000)
	await flush()
	assert.equal(net.calls.length, 4)
	assert.deepEqual(net.calls.slice(1).map((c) => c.body.click), ['guildhall://session/e', 'guildhall://session/f', 'guildhall://session/g'])
	assert.deepEqual(logs, [])
})

test('posts still pending from earlier polls are what make the server "slow"', async () => {
	const logs: string[] = []
	const net = fake(() => new Promise<Response>(() => {}))
	const n = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader: () => true, log: (l) => logs.push(l), fetch: net.fetch })
	for (const [i, id] of ['a', 'b', 'c', 'd'].entries()) settleAll(n, [id], 'needs', i * 20_000)
	assert.equal(net.calls.length, 3)
	assert.equal(logs.length, 1)
	assert.match(logs[0], /slow to answer/)
})

test('a token file with a second line is refused without repeating it', async () => {
	const file = path.join(dir, 'TEST-ONLY-two-line-token')
	for (const body of ['TEST-ONLY-tok\nsecond', 'TEST-ONLY-tok\r\nsecond\r\n', 'TEST-ONLY tok']) {
		fs.writeFileSync(file, body, { mode: 0o600 })
		const got = token(file) as { why: string }
		assert.match(got.why, /one line/)
		assert.doesNotMatch(got.why, /TEST-ONLY-tok|second/)
	}
	fs.unlinkSync(file)
})

test('an error fetch raises before sending is logged without its message, which can quote the token', async () => {
	const file = path.join(dir, 'TEST-ONLY-token-for-errors')
	fs.writeFileSync(file, 'TEST-ONLY-tok\n', { mode: 0o600 })
	const logs: string[] = []
	// What fetch really throws for a bad header, measured: the header value is in the message.
	const net = fake(async () => {
		throw new TypeError('Headers.append: "Bearer TEST-ONLY-tok" is an invalid header value.')
	})
	const n = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader: () => true, log: (l) => logs.push(l), tokenFile: file, fetch: net.fetch })
	settleAll(n, ['a'], 'needs')
	await flush()
	assert.equal(logs.length, 1)
	assert.match(logs[0], /could not reach/)
	assert.doesNotMatch(logs[0], /TEST-ONLY-tok/)
	fs.unlinkSync(file)
})

test('a redirect is not followed, so the body cannot be re-posted to another host', async () => {
	const logs: string[] = []
	const bounce = http.createServer((req, res) => {
		req.resume()
		res.writeHead(307, { location: `${URL_}/` }).end()
	})
	await new Promise<void>((r) => bounce.listen(0, '127.0.0.1', () => r()))
	const at = `http://127.0.0.1:${(bounce.address() as { port: number }).port}`
	const n = new Notifier({ settings: () => ({ url: at, topic: TOPIC }), leader: () => true, log: (l) => logs.push(l) })
	settleAll(n, ['a'], 'needs')
	const got = await take()
	bounce.close()
	bounce.closeAllConnections()
	assert.equal(got.length, 0)
	assert.equal(logs.length, 1)
	assert.match(logs[0], /redirect \(307\)/)
})

test('a session missing from one poll keeps its history, and is not announced again', async () => {
	const net = fake()
	const n = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader: () => true, log: () => {}, fetch: net.fetch })
	settleAll(n, ['a'], 'needs')
	n.observe([], 12_000)
	for (let t = 14_000; t <= 30_000; t += 2_000) n.observe([session('a', 'needs')], t)
	await flush()
	assert.equal(net.calls.length, 1)
	// Gone for longer than the grace period: forgotten, so a return is a new session.
	n.observe([], 32_000)
	n.observe([], 100_000)
	for (let t = 102_000; t <= 112_000; t += 2_000) n.observe([session('a', 'needs')], t)
	await flush()
	assert.equal(net.calls.length, 2)
})

test('needs flapping with idle is quieted; a new question after some work is not', async () => {
	const net = fake()
	const n = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader: () => true, log: () => {}, fetch: net.fetch })
	n.observe([session('a', 'done')], 0)
	// needs for 7s, idle for 7s, for a minute: every needs settles.
	for (let t = 2_000; t <= 60_000; t += 1_000) n.observe([session('a', Math.floor(t / 7_000) % 2 ? 'needs' : 'done')], t)
	await flush()
	assert.equal(net.calls.length, 2)
	// Asked, answered, worked, asked again twenty seconds after the first: both are news.
	const m = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader: () => true, log: () => {}, fetch: net.fetch })
	settleAll(m, ['b'], 'needs')
	m.observe([session('b', 'working')], 12_000)
	m.observe([session('b', 'working')], 20_000)
	m.observe([session('b', 'needs')], 22_000)
	m.observe([session('b', 'needs')], 30_000)
	await flush()
	assert.equal(net.calls.length, 4)
})

test('a second question inside the quiet window is held, then sent, never lost', async () => {
	const net = fake()
	const n = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader: () => true, log: () => {}, fetch: net.fetch })
	n.observe([session('a', 'working')], 0)
	n.observe([session('a', 'needs')], 2_000)
	n.observe([session('a', 'needs')], 10_000)
	// Answered at the desk with the tool run falling between two polls, so busy is never
	// seen; then a second question 18 s after the first, left waiting for ten minutes.
	for (let t = 12_000; t <= 20_000; t += 2_000) n.observe([session('a', 'done')], t)
	for (let t = 22_000; t <= 600_000; t += 2_000) n.observe([session('a', 'needs')], t)
	await flush()
	assert.equal(net.calls.length, 2, 'the second question never reached the phone')
	assert.equal(net.calls[1].body.priority, 4)
})

test('the token is refused through a symlink or a FIFO, and the FIFO does not hang the poll', async () => {
	const real = path.join(dir, 'TEST-ONLY-real-token')
	const link = path.join(dir, 'TEST-ONLY-linked-token')
	fs.writeFileSync(real, 'TEST-ONLY-tok\n', { mode: 0o600 })
	fs.symlinkSync(real, link)
	assert.match((token(link) as { why: string }).why, /symlink/)
	// No FIFOs and no mkfifo on Windows; a named pipe never sits at a file path.
	if (WIN) {
		for (const f of [real, link]) fs.unlinkSync(f)
		return
	}
	const fifo = path.join(dir, 'TEST-ONLY-fifo-token')
	await new Promise((r) => spawn('mkfifo', ['-m', '600', fifo]).on('exit', r))
	assert.match((token(fifo) as { why: string }).why, /not a regular file/)
	for (const f of [real, link, fifo]) fs.unlinkSync(f)
})

test('a LAN name is used, with a one-time note that it is private only on this network', async () => {
	for (const h of ['10.0.0.2', '192.168.1.5', 'mac-mini', 'mac.local', '[fd12::1]']) assert.equal(roaming(h), true, h)
	for (const h of ['127.0.0.1', 'localhost', '100.64.0.1', 'mac.TEST-ONLY.ts.net', '[::1]', '[fd7a:115c:a1e0::1]']) assert.equal(roaming(h), false, h) // allow-personal: first CGNAT address, not a real machine
	const logs: string[] = []
	const net = fake()
	const n = new Notifier({ settings: () => ({ url: 'http://mac-mini:2586', topic: TOPIC }), leader: () => true, log: (l) => logs.push(l), fetch: net.fetch })
	settleAll(n, ['a'], 'needs')
	settleAll(n, ['b'], 'needs', 20_000)
	await flush()
	assert.equal(net.calls.length, 2)
	assert.equal(logs.length, 1)
	assert.match(logs[0], /mac-mini.*\.ts\.net/)
	const quiet: string[] = []
	const m = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader: () => true, log: (l) => quiet.push(l), fetch: net.fetch })
	settleAll(m, ['a'], 'needs')
	await flush()
	assert.deepEqual(quiet, [])
})

test("the room's notify log is private and appends", () => {
	const file = path.join(dir, 'TEST-ONLY-notify.log')
	fs.writeFileSync(file, '', { mode: 0o644 })
	fs.chmodSync(file, 0o644)
	const log = fileLog(file)
	log('first')
	log('second')
	// No POSIX modes on Windows; the profile's ACL is what keeps it private there.
	if (!WIN) assert.equal(fs.statSync(file).mode & 0o777, 0o600)
	assert.match(fs.readFileSync(file, 'utf8'), /first\n.*second\n$/)
	fs.unlinkSync(file)
})

test("a command's one-off post makes the room's checks, and its reasons never quote the URL", async () => {
	const f = fake()
	const body = { title: 't', message: 'm', priority: 4, tags: ['key'] }
	assert.deepEqual(await real.postOnce({ url: URL_, topic: TOPIC }, body, { fetch: f.fetch, tokenFile: path.join(dir, 'no-token') }), { ok: true })
	assert.equal(f.calls[0].body.topic, TOPIC)
	assert.equal(f.calls[0].init.redirect, 'manual')
	// A public host is refused before anything is sent, as the room refuses it.
	const pub = fake()
	const r = await real.postOnce({ url: 'https://ntfy.example.com/?auth=TEST-ONLY-secret', topic: TOPIC }, body, { fetch: pub.fetch })
	assert.equal(pub.calls.length, 0)
	assert.ok('why' in r && !r.why.includes('TEST-ONLY-secret'))
	const bad = await real.postOnce({ url: 'not a url TEST-ONLY-secret', topic: TOPIC }, body, { fetch: pub.fetch })
	assert.ok('why' in bad && !bad.why.includes('TEST-ONLY-secret'), 'an unparseable URL is not quoted back')
	const refused = await real.postOnce({ url: URL_, topic: TOPIC }, body, { fetch: fake(async () => new Response('', { status: 403 })).fetch, tokenFile: path.join(dir, 'no-token') })
	assert.ok('why' in refused && /answered 403/.test(refused.why) && !refused.why.includes(URL_))
})

test('a grant request is one notification, linked to that computer in the grants screen, whoever leads', async () => {
	const f = fake()
	const n = new Notifier({ settings: () => ({ url: URL_, topic: TOPIC }), leader: () => false, log: () => {}, tokenFile: path.join(dir, 'no-token'), fetch: f.fetch })
	n.alert('A computer asks to control this one', '100.64.0.2 — code 4821', real.selfGrantsLink('Studio-PC', 4319)) // allow-personal: a synthetic CGNAT address
	await flush()
	assert.equal(f.calls.length, 1)
	assert.equal(f.calls[0].body.click, 'guildhall://grants?computer=studio-pc:4319')
	assert.equal(f.calls[0].body.topic, TOPIC)
	assert.match(f.calls[0].body.message, /code 4821/)
	// and nothing at all when notifications are off
	const off = fake()
	new Notifier({ settings: () => null, leader: () => true, log: () => {}, fetch: off.fetch }).alert('x', 'y', 'guildhall://grants')
	await flush()
	assert.equal(off.calls.length, 0)
})
