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

/** POST /api/grant/request {label?, minutes?} → {id, code, minutes} */
export async function grantRequestRoute(c: Call) {
	if (!c.opts.control?.()) return json(c, 403, { error: 'control is off' })
	if (!controlReachable(c.addr)) return json(c, 403, { error: 'control is loopback or tailnet only' })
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
