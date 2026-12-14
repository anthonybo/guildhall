/**
 * `guildhall --on <host[:port]> <command>`: drive another computer's guildhall with a
 * time-limited grant instead of its control password (see src/grants.ts for the design).
 *
 *   request [minutes]       ask for control; the owner approves on that computer
 *   status                  how long the grant has left, and whether it still works
 *   sessions                its sessions: id, state, project, where
 *   screen <id> [lines]     what a session's terminal shows, as plain text
 *   send <id> <text…>       type a message into a session
 *   key <id> <key>          press up, down, enter or escape in a session
 *
 * The token is stored mode 600 under the config directory and NEVER printed: it is
 * read off disk by each command and goes only into a request header. Plain http, because
 * this is for a tailnet, which is already encrypted end to end.
 */
import crypto from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { load as loadConfig } from '../config.ts'
import { grantsLink, postOnce } from '../notify.ts'
import { writePrivate } from '../privatefile.ts'

const DEFAULT_PORT = 4319
const POLL_MS = 2000
const WAIT_MS = 15 * 60_000 // as long as the target keeps the request (src/grants.ts PENDING_MS)

type Stored = { host: string; token: string; expires: number }

const configDir = () => process.env.GUILDHALL_CONFIG_DIR || path.join(os.homedir(), '.config', 'guildhall')

/** `pc`, `pc:4400` or a tailnet IP → the address and the file its grant lives in. */
export function target(arg: string) {
	const m = /^([A-Za-z0-9.-]+)(?::(\d{1,5}))?$/.exec(arg)
	if (!m) return null
	const port = m[2] ? Number(m[2]) : DEFAULT_PORT
	const name = `${m[1]}:${port}`
	return { name, host: m[1]!.toLowerCase(), port, base: `http://${name}`, file: path.join(configDir(), 'grants', `${m[1]}_${port}.json`) }
}

const hhmm = (t: number) => new Date(t).toTimeString().slice(0, 5)

type Target = NonNullable<ReturnType<typeof target>>

function load(t: Target): Stored | null {
	try {
		const s = JSON.parse(fs.readFileSync(t.file, 'utf8')) as Stored
		return typeof s.token === 'string' && s.expires > Date.now() ? s : null
	} catch {
		return null
	}
}

class Unreachable extends Error {}

async function call(t: Target, p: string, init: RequestInit = {}): Promise<{ status: number; text: string }> {
	try {
		const res = await fetch(t.base + p, { ...init, signal: AbortSignal.timeout(15_000), redirect: 'manual' })
		return { status: res.status, text: await res.text() }
	} catch {
		throw new Unreachable(`cannot reach ${t.base} — is guildhall serving there, shared with this computer, with control on?`)
	}
}

const errorOf = (text: string) => {
	try {
		return String(JSON.parse(text).error ?? text)
	} catch {
		return text.slice(0, 200)
	}
}

/** Every command but `request` needs a live grant; say how to get one when there is none. */
function grant(t: Target): Stored {
	const g = load(t)
	if (!g) throw new Error(`no grant for ${t.name} (or it expired) — ask for one: guildhall --on ${t.name} request [15|60|480]`)
	return g
}

/** A request the grant was refused for: it was revoked, expired, or the target restarted. */
async function granted(t: Target, p: string, init: RequestInit = {}) {
	const g = grant(t)
	const r = await call(t, p, { ...init, headers: { ...(init.headers as Record<string, string>), 'x-guildhall-grant': g.token } })
	if (r.status === 401) throw new Error(`${t.name} refused the grant (revoked, expired, or it restarted) — ask again: guildhall --on ${t.name} request`)
	if (r.status === 429) throw new Error(`${t.name} says: ${errorOf(r.text)}`)
	return r
}

/**
 * Tell the owner's phone, from THIS computer, that the target is waiting for an approval.
 *
 * The target notifies only if IT has notify settings, and the computer being asked is
 * usually one that does not (a PC the phone has never been pointed at), so a request there
 * buzzed nobody and sat unseen for its fifteen minutes. The asking computer is the one the
 * owner set up — the Mac whose ntfy server the phone already listens to — so it says so too.
 *
 * SECURITY: this is only a pointer. The code in it is what the target told US, and the app
 * must not treat it as the code to compare: approval happens against the target's own list
 * (`/api/grants`) with the target's control password, and the code shown for approval comes
 * from that list. Anyone who can post to the topic could send this notification.
 *
 * Returns the one line to print. Never the topic or the URL: see postOnce.
 */
async function tellPhone(t: Target, ask: { code: string; minutes: number }, me: string): Promise<string> {
	const n = loadConfig().notify
	if (!n) return `Your phone was not notified (no notify settings on this computer) — approve it in ${t.name}'s browser or the Guildhall app.`
	const sent = await postOnce(n, {
		title: `${t.host} — a computer asks for control`,
		message: `code ${ask.code} · ${me} asks for ${ask.minutes} min`,
		// 4 = high, as for a session waiting on you: nothing happens until someone answers.
		priority: 4,
		tags: ['key'],
		click: grantsLink(t.host, t.port),
	})
	return 'ok' in sent ? 'Sent a notification to your phone.' : `Your phone was not notified: ${sent.why} — approve it in ${t.name}'s browser or the Guildhall app.`
}

async function request(t: Target, minutes: string | undefined) {
	const label = os.hostname().split('.')[0] ?? ''
	const r = await call(t, '/api/grant/request', {
		method: 'POST',
		headers: { 'content-type': 'application/json' },
		body: JSON.stringify({ label, minutes: minutes === undefined ? undefined : Number(minutes) }),
	})
	if (r.status !== 200) throw new Error(`${t.name} refused the request: ${errorOf(r.text)}`)
	const ask = JSON.parse(r.text) as { id: string; code: string; minutes: number }
	console.log(`Asked ${t.name} for control for ${ask.minutes} min. Check it shows code ${ask.code} and approve it there.`)
	console.log(await tellPhone(t, ask, label))
	const until = Date.now() + WAIT_MS + POLL_MS
	while (Date.now() < until) {
		await new Promise((res) => setTimeout(res, POLL_MS))
		const p = await call(t, `/api/grant/request?id=${encodeURIComponent(ask.id)}`)
		if (p.status === 404) throw new Error(`the request is gone — it expired, or ${t.name} restarted`)
		if (p.status !== 200) throw new Error(`${t.name}: ${errorOf(p.text)}`)
		const a = JSON.parse(p.text) as { state: string; token?: string; expires?: number }
		if (a.state === 'pending') continue
		if (a.state === 'denied') throw new Error(`${t.name} denied the request`)
		if (a.state === 'expired' || !a.token || !a.expires) throw new Error('the request expired before it was approved')
		writePrivate(t.file, JSON.stringify({ host: t.name, token: a.token, expires: a.expires } satisfies Stored))
		console.log(`approved until ${hhmm(a.expires)}`)
		return
	}
	throw new Error('nobody approved it within fifteen minutes')
}

async function status(t: Target) {
	const g = load(t)
	if (!g) return console.log(`no grant for ${t.name} — ask for one: guildhall --on ${t.name} request [15|60|480]`)
	const left = Math.round((g.expires - Date.now()) / 60_000)
	const r = await granted(t, '/api/sessions')
	console.log(r.status === 200 ? `grant for ${t.name} until ${hhmm(g.expires)} (${left} min left)` : `${t.name} answered ${r.status}: ${errorOf(r.text)}`)
}

async function sessions(t: Target) {
	const r = await granted(t, '/api/sessions')
	if (r.status !== 200) throw new Error(`${t.name}: ${errorOf(r.text)}`)
	const list = (JSON.parse(r.text).sessions ?? []) as { id: string; proj: string; state: string; host?: string; workspace?: string; surface?: string; tab?: number }[]
	if (!list.length) return console.log('no sessions')
	for (const s of list) {
		const where = s.workspace ? `${s.host ?? 'cmux'} tab ${s.tab ?? '?'}${s.surface ? ` pane ${s.surface.slice(0, 8)}` : ''}` : 'no terminal'
		console.log(`${s.id}  ${s.state.padEnd(7)}  ${s.proj}  (${where})`)
	}
}

/** A render_grid as plain text: each row's spans placed at their columns. */
export function gridText(grid: { rows: number; row_spans: { row: number; column: number; text: string }[] }): string[] {
	const rows: string[] = Array.from({ length: grid.rows }, () => '')
	for (const sp of grid.row_spans) {
		const line = rows[sp.row] ?? ''
		rows[sp.row] = line.padEnd(sp.column) + sp.text
	}
	return rows.map((r) => r.trimEnd())
}

async function screen(t: Target, id: string | undefined, lines: string | undefined) {
	if (!id) throw new Usage()
	const r = await granted(t, `/api/screen?id=${encodeURIComponent(id)}`)
	if (r.status !== 200) throw new Error(`${t.name}: ${errorOf(r.text)}`)
	const rows = gridText(JSON.parse(r.text).render_grid)
	while (rows.length && !rows[rows.length - 1]) rows.pop()
	const n = Number(lines)
	console.log((Number.isInteger(n) && n > 0 ? rows.slice(-n) : rows).join('\n'))
}

async function act(t: Target, p: string, body: object, done: string) {
	const r = await granted(t, p, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) })
	if (r.status !== 200) throw new Error(`${t.name}: ${errorOf(r.text)}`)
	console.log(done)
}

class Usage extends Error {}

const USAGE = `guildhall --on <host[:port]> request [15|60|480]   ask for control; approve it on that computer
guildhall --on <host> status                         how long the grant has left
guildhall --on <host> sessions                       its sessions
guildhall --on <host> screen <sessionId> [lines]     a session's screen, as text
guildhall --on <host> send <sessionId> <text…>       type a message into a session
guildhall --on <host> key <sessionId> <up|down|enter|escape>`

/** Run one command; the exit code. `args` is everything after `--on`. */
export async function remote(args: string[]): Promise<number> {
	const t = args[0] ? target(args[0]) : null
	const [cmd, a, ...rest] = args.slice(1)
	try {
		if (!t || !cmd) throw new Usage()
		if (cmd === 'request') await request(t, a)
		else if (cmd === 'status') await status(t)
		else if (cmd === 'sessions') await sessions(t)
		else if (cmd === 'screen') await screen(t, a, rest[0])
		else if (cmd === 'send' && a && rest.length) await act(t, '/api/send', { id: a, text: rest.join(' '), key: crypto.randomBytes(12).toString('hex') }, 'sent')
		else if (cmd === 'key' && a && rest[0]) await act(t, '/api/key', { id: a, key: rest[0] }, `pressed ${rest[0]}`)
		else throw new Usage()
		return 0
	} catch (e) {
		if (e instanceof Usage) {
			console.error(USAGE)
			return 2
		}
		console.error(`guildhall: ${e instanceof Error ? e.message : String(e)}`)
		return 1
	}
}
