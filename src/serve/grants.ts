/**
 * The grant routes (see grants.ts for what a grant is and why it is shaped this way), and
 * the one check every read and act route makes: the control password, or a live grant.
 *
 *   POST /api/grant/request   another computer asks — no credential, loopback or tailnet only
 *   GET  /api/grant/request   it polls for the answer — only from the address that asked
 *   GET  /api/grants          the owner sees requests and grants   ┐ the control password,
 *   POST /api/grant/approve   … approves one, for a duration       │ and ONLY the password:
 *   POST /api/grant/deny      … refuses one                        │ a grant is refused here,
 *   POST /api/grant/revoke    … ends one early                     ┘ so it cannot escalate
 */
import os from 'node:os'
import { tailscaleAddress } from '../sharing.ts'
import { controlAttempt, controlLockedFor, controlReachable } from '../controlauth.ts'
import { approveGrant, denyGrant, grantFor, listGrants, pollGrant, requestGrant, revokeGrant } from '../grants.ts'
import { type Call, MIME, readBody, send } from './http.ts'

export const GRANT_HEADER = 'x-guildhall-grant'

/**
 * The control check, password or grant. Replaces the bare `controlAttempt` in every route
 * that reads or acts on a session; the routes still check control-on, reach and the lockout
 * first, in that order, so a grant passes exactly the gates a password does.
 *
 * A grant header that does not match a live grant FROM THIS ADDRESS is a wrong password for
 * the throttle. Otherwise a stolen-and-replayed or guessed token could be tried for free.
 * A request carrying a grant header is judged on the grant alone, whatever else it carries.
 */
export function controlPasses(c: Call): boolean {
	const offered = c.req.headers[GRANT_HEADER]
	if (offered !== undefined) {
		const g = grantFor(c.addr, String(offered))
		if (g) {
			c.grant = { label: g.label || g.from }
			return true
		}
		controlAttempt(c.addr, undefined)
		return false
	}
	return controlAttempt(c.addr, c.req.headers['x-guildhall-control'] as string | undefined)
}

/**
 * Whether a grant stands in for the view passcode on this request. A grant is a stronger
 * thing than the passcode, so it implies it — but only while control is on and from a
 * place control is allowed, so switching control off closes the view to grants too.
 */
export function viewByGrant(c: Call): boolean {
	if (c.req.headers[GRANT_HEADER] === undefined) return false
	if (!c.opts.control?.() || !controlReachable(c.addr) || controlLockedFor(c.addr) > 0) return false
	return controlPasses(c)
}

/** Who did it, for the line on this machine's screen: a grant by its name, else "remote". */
export const actor = (c: Call) => (c.grant ? `grant ${c.grant.label}` : undefined)

const json = (c: Call, status: number, body: unknown) => send(c.res, status, MIME['.json'], JSON.stringify(body))

/**
 * Whether a request without credentials came from a program rather than a web page.
 *
 * Asking needs no credential, so the source address is all there is — and a web page can
 * borrow this machine's. A page on any site can POST to 127.0.0.1 from the owner's own
 * browser, and a DNS-rebinding page can even read the answer; either would file a request
 * that shows as "127.0.0.1", the most trusted-looking address there is. So:
 *
 *  - no `Origin` header: a browser always sends one on a cross-site POST or fetch, and the
 *    command line never does;
 *  - `Host` must name this machine (loopback, its Tailscale address, its own name or its
 *    MagicDNS name), which is what a rebinding page cannot fake — its Host is its own domain;
 *  - a POST must say `content-type: application/json`, which a cross-site page can only
 *    send after a preflight this server never answers.
 */
export function fromAProgram(c: Call, post: boolean): string | null {
	const h = c.req.headers
	if (h.origin !== undefined) return 'a web page cannot ask for control'
	if (post && !/^application\/json\b/i.test(String(h['content-type'] ?? ''))) return 'send content-type: application/json'
	if (!ourHost(String(h.host ?? ''))) return "unknown Host: use this computer's name or its Tailscale address"
	return null
}

/** Host header (`name[:port]`, `[v6]:port`) → whether it names this machine. */
export function ourHost(host: string, me = os.hostname(), ts = tailscaleAddress()): boolean {
	const name = host
		.replace(/:\d+$/, '')
		.replace(/^\[|\]$/g, '')
		.toLowerCase()
	if (!name) return false
	if (name === 'localhost' || name === '::1' || /^127\./.test(name)) return true
	if (ts && name === ts) return true
	const short = me.split('.')[0]!.toLowerCase()
	// The bare name, or MagicDNS's full form `<name>.<tailnet>.ts.net`.
	return name === short || name === me.toLowerCase() || (name.startsWith(`${short}.`) && name.endsWith('.ts.net'))
}

/** POST /api/grant/request {label?, minutes?} → {id, code, minutes} */
export async function grantRequestRoute(c: Call) {
	if (!c.opts.control?.()) return json(c, 403, { error: 'control is off' })
	if (!controlReachable(c.addr)) return json(c, 403, { error: 'control is loopback or tailnet only' })
	const notProgram = fromAProgram(c, true)
	if (notProgram) return json(c, 403, { error: notProgram })
	let body: { label?: unknown; minutes?: unknown } = {}
	try {
		const raw = await readBody(c.req, 1024)
		body = raw ? JSON.parse(raw) : {}
	} catch {
		return json(c, 400, { error: 'bad json' })
	}
	const r = requestGrant(c.addr, body ?? {})
	if (!r.ok) return json(c, r.status, { error: r.error })
	const q = r.request
	c.opts.onGrant?.({ kind: 'asked', from: q.from, label: q.label, code: q.code, minutes: q.minutes })
	return json(c, 200, { id: q.id, code: q.code, minutes: q.minutes })
}

/** GET /api/grant/request?id= → {state, …}. A 404 to anyone but the address that asked. */
export function grantPollRoute(c: Call) {
	if (!c.opts.control?.()) return json(c, 403, { error: 'control is off' })
	if (!controlReachable(c.addr)) return json(c, 403, { error: 'control is loopback or tailnet only' })
	// The same test as asking: the answer carries the token, so a page must not read it.
	const notProgram = fromAProgram(c, false)
	if (notProgram) return json(c, 403, { error: notProgram })
	const answer = pollGrant(c.addr, c.url.searchParams.get('id') ?? '')
	if (!answer) return json(c, 404, { error: 'no such request' })
	return json(c, 200, answer)
}

/**
 * The gate for managing grants: the other control routes' gate, minus the grant. Same order,
 * same lockout accounting — and a grant header is refused outright rather than judged, so
 * no grant can approve, deny, revoke or even list grants. Not counted against the lockout:
 * a grant is never accepted here, so there is nothing to guess.
 */
async function ownerOnly(c: Call): Promise<boolean> {
	if (!c.opts.control?.()) return (json(c, 403, { error: 'control is off' }), false)
	if (!controlReachable(c.addr)) return (json(c, 403, { error: 'control is loopback or tailnet only' }), false)
	if (c.req.headers[GRANT_HEADER] !== undefined) return (json(c, 403, { error: 'a grant cannot manage grants; use the control password' }), false)
	const wait = controlLockedFor(c.addr)
	if (wait > 0) return (json(c, 429, { error: `too many wrong tries, wait ${Math.ceil(wait / 1000)}s` }), false)
	if (!controlAttempt(c.addr, c.req.headers['x-guildhall-control'] as string | undefined)) return (json(c, 401, { error: 'wrong control password' }), false)
	return true
}

async function idBody(c: Call): Promise<{ id: string; minutes?: unknown } | null> {
	try {
		const b = JSON.parse(await readBody(c.req, 1024))
		return typeof b?.id === 'string' ? b : null
	} catch {
		return null
	}
}

/** GET /api/grants → {pending: [...], active: [...]}. Never a token. */
export async function grantsRoute(c: Call) {
	if (!(await ownerOnly(c))) return
	return json(c, 200, listGrants())
}

export async function grantApproveRoute(c: Call) {
	if (!(await ownerOnly(c))) return
	const b = await idBody(c)
	if (!b) return json(c, 400, { error: 'bad json' })
	const r = approveGrant(b.id, b.minutes)
	if (!r.ok) return json(c, r.status, { error: r.error })
	c.opts.onGrant?.({ kind: 'approved', from: r.grant.from, label: r.grant.label, expires: r.grant.expires })
	return json(c, 200, { ok: true, expires: r.grant.expires })
}

export async function grantDenyRoute(c: Call) {
	if (!(await ownerOnly(c))) return
	const b = await idBody(c)
	if (!b) return json(c, 400, { error: 'bad json' })
	const p = denyGrant(b.id)
	if (!p) return json(c, 404, { error: 'no such request' })
	c.opts.onGrant?.({ kind: 'denied', from: p.from, label: p.label })
	return json(c, 200, { ok: true })
}

export async function grantRevokeRoute(c: Call) {
	if (!(await ownerOnly(c))) return
	const b = await idBody(c)
	if (!b) return json(c, 400, { error: 'bad json' })
	const g = revokeGrant(b.id)
	if (!g) return json(c, 404, { error: 'no such grant' })
	c.opts.onGrant?.({ kind: 'revoked', from: g.from, label: g.label })
	return json(c, 200, { ok: true })
}
