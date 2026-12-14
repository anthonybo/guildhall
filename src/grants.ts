/**
 * Time-limited control grants: another computer asks, the owner approves on THIS one.
 *
 * The case it exists for is the owner's own Mac, where an agent works, reading and typing
 * into sessions on the owner's PC. Typing the control password into the Mac would put the
 * one credential that can run commands here into another machine's shell history, config
 * and agent context, for good. "Trust that machine forever" was rejected outright. So the
 * other computer asks, this computer shows a four-digit code on its own screen, and the
 * owner — looking at both — approves it for 15 minutes, an hour, or eight hours.
 *
 * What makes a grant safe to hand out:
 *
 *  - It is BOUND to the address that asked. A token copied off the requester and replayed
 *    from anywhere else is refused, and counted as a wrong password.
 *  - It EXPIRES, and approving a longer one needs the control password every time.
 *  - It cannot manage grants. Only the real control password approves, denies or revokes,
 *    so a grant can never extend itself or mint another (serve/grants.ts).
 *  - The server keeps only sha256(token). The token is made at the moment the requester
 *    collects it, so the plaintext never sits in this process waiting to be picked up.
 *  - It lives in MEMORY only. A restart revokes every grant, which is the right default for
 *    something meant to last an afternoon: the safe failure is "ask again", never "still
 *    trusted after a reboot nobody connected with it".
 *
 * Every map here is bounded and pruned on use. This codebase had a 977MB leak from a map
 * that only ever grew, so nothing is added without a cap and an expiry.
 */
import crypto from 'node:crypto'
import { controlReachable } from './controlauth.ts'

/** The durations on offer, in minutes. A request or approval is rounded DOWN to one of
 *  these, never up: asking for 61 minutes gets an hour, not eight. */
export const DURATIONS = [15, 60, 480] as const
const DEFAULT_MINUTES = 60
/** How long a request waits for the owner. Long enough to walk to the other computer. */
const PENDING_MS = 5 * 60_000
/** At most this many requests a minute from one address — the screen and the phone are
 *  told about every one, and a tailnet peer must not be able to spam either. */
const PER_MINUTE = 5
/** Caps, so no input can grow these maps without bound. A household has a few computers. */
const MAX_PENDING = 16
const MAX_ACTIVE = 16
const LINGER_MS = 60_000

export type Pending = { id: string; from: string; label: string; code: string; minutes: number; created: number; until: number; state: 'pending' | 'denied' | 'approved' }
type Grant = { id: string; from: string; label: string; expires: number; hash: Buffer | null }

const pending = new Map<string, Pending>()
const grants = new Map<string, Grant>()
/** When each address last asked, for the rate limit. */
const asked = new Map<string, number[]>()

/** One spelling per address, so `::ffff:127.0.0.1` and `127.0.0.1` are the same caller. */
export const normalize = (addr: string) => addr.replace(/^::ffff:/i, '').toLowerCase()

/** Round down to an offered duration; anything unusable is the default. */
export function clampMinutes(m: unknown): number {
	const n = Number(m)
	if (!Number.isFinite(n) || m === undefined || m === null || m === '') return DEFAULT_MINUTES
	let pick: number = DURATIONS[0]
	for (const d of DURATIONS) if (n >= d) pick = d
	return pick
}

/**
 * What the requester says it is, made safe to put on a screen. Shown as "says it is …"
 * because nothing checks it: the address is the fact, the label is a claim.
 * Letters, digits and a little punctuation only — no escapes for the terminal to obey.
 */
export function cleanLabel(raw: unknown): string {
	return String(raw ?? '')
		.replace(/[^\p{L}\p{N} ._@()'-]/gu, '')
		.replace(/\s+/g, ' ')
		.trim()
		.slice(0, 40)
}

const hash = (token: string) => crypto.createHash('sha256').update(token).digest()

/** Drop whatever has run out. Called on every entry point, so nothing outlives its time. */
export function prune(now = Date.now()) {
	for (const [id, p] of pending) {
		// Kept a minute past its time, so a requester polling then is told "expired" rather
		// than "no such request" — which would read like a restart.
		if (now <= p.until + LINGER_MS) continue
		pending.delete(id)
		// Approved but never collected: the grant has no token and never will.
		const g = grants.get(id)
		if (g && !g.hash) grants.delete(id)
	}
	for (const [id, g] of grants) if (now >= g.expires) grants.delete(id)
	for (const [a, times] of asked) {
		const keep = times.filter((t) => now - t < 60_000)
		if (keep.length) asked.set(a, keep)
		else asked.delete(a)
	}
}

export type Refusal = { ok: false; status: number; error: string }

/** A new request from `addr`. Control being off is the route's to check; reach is here. */
export function requestGrant(addr: string, body: { label?: unknown; minutes?: unknown }, now = Date.now()): { ok: true; request: Pending } | Refusal {
	if (!controlReachable(addr)) return { ok: false, status: 403, error: 'control is loopback or tailnet only' }
	prune(now)
	const from = normalize(addr)
	const times = asked.get(from) ?? []
	if (times.length >= PER_MINUTE) return { ok: false, status: 429, error: 'too many requests, wait a minute' }
	times.push(now)
	asked.set(from, times)
	// One pending request per address: a new one replaces the old, so a requester that was
	// killed and run again is not locked out for five minutes by its own earlier ask.
	for (const [id, p] of pending) if (p.from === from && p.state === 'pending') pending.delete(id)
	if (pending.size >= MAX_PENDING) return { ok: false, status: 429, error: 'too many requests waiting' }
	const request: Pending = {
		id: crypto.randomBytes(16).toString('hex'),
		from,
		label: cleanLabel(body.label),
		code: String(crypto.randomInt(0, 10_000)).padStart(4, '0'),
		minutes: clampMinutes(body.minutes),
		created: now,
		until: now + PENDING_MS,
		state: 'pending',
	}
	pending.set(request.id, request)
	return { ok: true, request }
}

export type PollAnswer = { state: 'pending'; code: string } | { state: 'denied' } | { state: 'expired' } | { state: 'approved'; token: string; expires: number }

/**
 * The requester asking how its request went. Only the address that asked gets an answer —
 * anyone else is told nothing exists, so an id seen over a shoulder is worth nothing.
 * An approval is answered exactly once: the token is made here, its hash kept, and the
 * request forgotten.
 */
export function pollGrant(addr: string, id: string, now = Date.now()): PollAnswer | null {
	const p = pending.get(id)
	if (!p || p.from !== normalize(addr)) return null
	if (now > p.until) {
		pending.delete(id)
		const g = grants.get(id)
		if (g && !g.hash) grants.delete(id)
		return { state: 'expired' }
	}
	if (p.state === 'approved') {
		pending.delete(id)
		const g = grants.get(id)
		if (!g || g.hash || now >= g.expires) return { state: 'expired' }
		const token = crypto.randomBytes(32).toString('base64url')
		g.hash = hash(token)
		return { state: 'approved', token, expires: g.expires }
	}
	if (p.state === 'denied') {
		pending.delete(id)
		return { state: 'denied' }
	}
	return { state: 'pending', code: p.code }
}

/** The owner said yes. `minutes` from the approver wins over what was asked for. */
export function approveGrant(id: string, minutes: unknown, now = Date.now()): { ok: true; grant: { id: string; from: string; label: string; expires: number } } | Refusal {
	prune(now)
	const p = pending.get(id)
	if (!p || p.state !== 'pending' || now > p.until) return { ok: false, status: 404, error: 'no such request' }
	if (grants.size >= MAX_ACTIVE) return { ok: false, status: 429, error: 'too many grants at once, revoke one' }
	p.state = 'approved'
	// Time to collect it, counted from now: an approval in the request's last second must
	// still reach a requester polling every two.
	p.until = Math.max(p.until, now + 60_000)
	const g: Grant = { id, from: p.from, label: p.label, expires: now + clampMinutes(minutes ?? p.minutes) * 60_000, hash: null }
	grants.set(id, g)
	return { ok: true, grant: { id, from: g.from, label: g.label, expires: g.expires } }
}

export function denyGrant(id: string, now = Date.now()): Pending | null {
	prune(now)
	const p = pending.get(id)
	if (!p || p.state !== 'pending' || now > p.until) return null
	p.state = 'denied'
	return p
}

export function revokeGrant(id: string, now = Date.now()): { from: string; label: string } | null {
	prune(now)
	const g = grants.get(id)
	if (!g) return null
	grants.delete(id)
	pending.delete(id)
	return { from: g.from, label: g.label }
}

/**
 * The grant a token stands for, if it is live and presented from the address it was given
 * to. Null for anything else — the caller counts that as a wrong password.
 */
export function grantFor(addr: string, token: string | undefined, now = Date.now()): { id: string; from: string; label: string; expires: number } | null {
	if (!token || token.length > 128) return null
	prune(now)
	const h = hash(token)
	const from = normalize(addr)
	for (const g of grants.values()) {
		if (!g.hash || !crypto.timingSafeEqual(g.hash, h)) continue
		// Expiry is checked here as well as pruned above, so the refusal does not depend on
		// prune having run: either alone refuses an expired grant (mutation-checked).
		if (now >= g.expires || g.from !== from) return null
		return { id: g.id, from: g.from, label: g.label, expires: g.expires }
	}
	return null
}

/** For the owner: who is asking and who holds a grant. Never a token or a hash. */
export function listGrants(now = Date.now()) {
	prune(now)
	return {
		pending: [...pending.values()]
			.filter((p) => p.state === 'pending' && now <= p.until)
			.map((p) => ({ id: p.id, from: p.from, label: p.label, code: p.code, minutes: p.minutes, ageMs: now - p.created })),
		active: [...grants.values()].map((g) => ({ id: g.id, from: g.from, label: g.label, expires: g.expires })),
	}
}

/** The newest request still waiting, for the room's line and its approve key. */
export function newestPending(now = Date.now()): Pending | null {
	prune(now)
	let best: Pending | null = null
	for (const p of pending.values()) if (p.state === 'pending' && now <= p.until && (!best || p.created > best.created)) best = p
	return best
}

/** Tests only: how much is being held, to show pruning keeps it bounded. */
export const heldCounts = () => ({ pending: pending.size, grants: grants.size, asked: asked.size })

/** Tests only: forget everything, as a restart would. */
export function resetGrants() {
	pending.clear()
	grants.clear()
	asked.clear()
}
