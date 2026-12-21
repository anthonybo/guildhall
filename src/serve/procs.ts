/**
 * The process list and ending a stuck program (B-34): `GET /api/desktop/procs` and
 * `POST /api/desktop/kill {pid, name}`.
 *
 * Both behind the terminal gate (desktop.ts `refused`): control on, this machine or
 * its tailnet, not locked out, the control password or a live grant. Ending a program
 * is an act like a send, so it is announced like one, under the grant's name when a
 * grant did it.
 */
import { protectedReason } from '../desktop/protect.ts'
import { actor } from './grants.ts'
import { type Call, MIME, readBody, send } from './http.ts'
import { refused, theFeed } from './desktop.ts'

export type Proc = { pid: number; name: string; title: string | null; mb: number; cpu: number | null }

const own = () => [process.pid, process.ppid, theFeed().pid ?? -1]

export async function procsRoute(c: Call) {
	if (refused(c)) return
	const r = await theFeed().json<Proc[]>('procs')
	if (!r.ok) return send(c.res, 503, MIME['.json'], JSON.stringify({ error: r.why }))
	// Each row says whether it may be ended, so the page never offers what will be refused.
	const ours = own()
	const procs = r.value.map((p) => ({ ...p, locked: protectedReason(p, ours) ?? null }))
	send(c.res, 200, MIME['.json'], JSON.stringify({ procs }))
}

export async function killRoute(c: Call) {
	if (refused(c)) return
	let body: { pid?: unknown; name?: unknown }
	try {
		body = JSON.parse(await readBody(c.req))
	} catch {
		return send(c.res, 400, MIME['.json'], '{"error":"bad json"}')
	}
	const pid = Number(body.pid)
	const name = String(body.name ?? '')
	// Names are checked by the helper against the live process; a line break here would
	// be a second command to it.
	if (!/^[^\r\n]{1,128}$/.test(name)) return send(c.res, 400, MIME['.json'], '{"error":"bad name"}')
	const no = protectedReason({ pid, name }, own())
	if (no) return send(c.res, 403, MIME['.json'], JSON.stringify({ error: no }))
	const r = await theFeed().json<{ ok: true }>(`kill ${pid} ${name}`)
	c.opts.onSend?.('this computer', `ended ${name} (pid ${pid})`, r.ok, actor(c))
	if (!r.ok) return send(c.res, 409, MIME['.json'], JSON.stringify({ error: r.why }))
	send(c.res, 200, MIME['.json'], '{"ok":true}')
}
