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

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-notify-'))
process.env.GUILDHALL_CONFIG_DIR = dir
const { Notifier, privateHost, target, token } = await import('./notify.ts')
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

/** Long enough for a fetch to the loopback server to land, or to have clearly not. */
const settle = () => new Promise((r) => setTimeout(r, 250))
const take = async () => {
	await settle()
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
