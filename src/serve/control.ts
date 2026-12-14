/**
 * The routes that act on a session: type into it, press a key, click a pane, attach an
 * image, start one. Everything here is behind the control gate, never the view passcode.
 *
 * Answering prompts from away: what changed, and what actually protects you.
 *
 * There used to be a guard here refusing any send to a session whose `waitingFor`
 * looked like a permission request. It has been removed because it did nothing.
 * `waitingFor` is not a field Claude Code writes: it is absent from the schema in
 * all thirteen live registry files on this machine, and the only value guildhall
 * ever puts there itself is the literal "answer a question", which the pattern did
 * not match. A guard that cannot fire is worse than no guard, because the README
 * described it as protection somebody was relying on.
 *
 * Answering prompts is now a deliberate feature — see `/api/key`. A session
 * blocked on a question is the exact moment being away from the machine hurts
 * most, and refusing to help then made the whole browser view decorative.
 *
 * What is actually holding the line, all of it real and all of it testable:
 *
 *  - control is off unless deliberately turned on, and it is its own switch
 *  - loopback or a tailnet only, never a plain LAN, whatever the config says
 *  - a separate password from the view passcode, scrypt-hashed, throttled
 *  - four keys and no more: up, down, enter, escape. No text, no letters, nothing
 *    that could type a command into a shell sitting at a prompt. The one command
 *    guildhall ever types into a shell is its own `cd <offered dir> && claude
 *    --resume|--session-id <uuid>`, built server-side, into a tab whose foreground
 *    is a bare shell — see `startIn`
 *  - every press is announced on the machine's own screen, so acting here
 *    remotely is possible and doing it unseen is not
 */
import path from 'node:path'
import { claim, finish, release } from '../once.ts'
import { controlAttempt, controlLockedFor, controlReachable } from '../controlauth.ts'
import { MAX_ASK, ask } from '../ask.ts'
import { MAX_UPLOAD, readBytes, saveUpload } from '../upload.ts'
import { type Result, askCodex, newSessionId, press as pressKey, spawn, startIn, trustNew, typable } from '../control.ts'
import { paneToStartIn, resumableSeat } from '../data/closed.ts'
import { rerollLook } from '../data/looks.ts'
import { liveSessions } from '../data/registry.ts'
import { startingSessions } from '../data/starting.ts'
import { createProject } from '../data/projects.ts'
import { type PaneRef, firstHost, hostOf, paneOf } from '../terminal/index.ts'
import { type Call, MIME, hostRefusal, readBody, send } from './http.ts'

/**
 * Typing into a session's real terminal.
 *
 * The only route in this server that changes anything outside itself, and
 * it is guarded four ways, each closing a different hole:
 *
 *  - the feature is off unless `control` was deliberately enabled;
 *  - the caller must be on loopback or a tailnet, because a shared secret
 *    on a LAN is one guest network away from running commands here;
 *  - the control token is required, and it is not the view passcode — a
 *    device that may watch has not thereby been trusted to type;
 *  - the token goes in a header, never a query string, so it cannot be
 *    captured by a proxy log, a referrer, or browser history.
 */
export async function sendRoute(c: Call) {
	const { req, res, addr, opts, sessions } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	// No cmux check HERE: this route serves both harnesses, and a Codex message goes
	// through the codex CLI, which has nothing to do with cmux. Gating the route
	// would have refused Codex sends on a machine where only cmux was unreachable.
	// The check sits below, on the branch that actually needs a cmux pane.
	const waitCtl = controlLockedFor(addr)
	if (waitCtl > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitCtl / 1000)}s"}`)
	if (!controlAttempt(addr, req.headers['x-guildhall-control'] as string | undefined)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	let body: { id?: string; text?: string; key?: string }
	try {
		// Room for the longest message ask() takes, as JSON: a control character
		// escapes to six bytes, so that is the worst case, plus the envelope.
		body = JSON.parse(await readBody(req, MAX_ASK * 6 + 1024))
	} catch {
		return send(res, 400, MIME['.json'], '{"error":"bad json"}')
	}
	/**
	 * At most once, however many times this is asked for.
	 *
	 * A lost reply looks exactly like a lost request, so a send that succeeded and
	 * failed to say so gets typed again by whoever is holding the phone. See
	 * once.ts, and MISTAKES.md for the five fixes that missed this.
	 *
	 * An absent key still sends: an older client must keep working, and it is no
	 * worse off than it was.
	 */
	const key = typeof body.key === 'string' && body.key.length >= 8 && body.key.length <= 128 ? body.key : null
	if (key) {
		const already = claim(key)
		if (already && 'done' in already) {
			// Byte-identical to what the first attempt returned, so a retry cannot be
			// told apart from the send that worked.
			res.writeHead(already.done.status, { 'content-type': MIME['.json'], 'cache-control': 'no-store' }).end(already.done.body)
			return
		}
		if (already) return send(res, 202, MIME['.json'], '{"ok":true,"note":"already sending that message"}')
	}
	/** Answer, and remember the answer against the key. */
	const reply = (status: number, payload: string) => {
		if (key) finish(key, { status, body: payload })
		return send(res, status, MIME['.json'], payload)
	}
	/** Refused before anything was typed: the key must stay usable. */
	const refuse = (status: number, payload: string) => {
		if (key) release(key)
		return send(res, status, MIME['.json'], payload)
	}
	const target = sessions().find((s) => s.id === body.id)
	if (!target) return refuse(404, '{"error":"no such session"}')
	// The fifth guard, and the one the other four missed.
	//
	// control.ts refuses `y`, `n`, `a` and `d` so that no remote caller can
	// approve tool use. But a permission prompt is a NUMBERED list — "1. Yes,
	// 2. Yes and don't ask again, 3. No" — and `ask` sends text followed by
	// Enter, so "1" walks straight through a refusal list built out of
	// letters. The guard was letter-shaped and the prompt is number-shaped.
	//
	// Claude Code's own registry reports which sessions are sitting on a modal
	// prompt, so this reads a first-party fact rather than guessing from the
	// screen — and a prompt that asks to run a command stays answerable only
	// by someone at the machine, which was the point of the whole design.
	// Checked before the workspace lookup: this is a refusal about what the
	// session is being asked, not about whether the plumbing to reach it exists.
	// A Codex session is not a cmux pane, so it is reached by its own route rather
	// than being refused for lacking a tab. Every guard above still applied: this
	// is only about which CLI carries the message the last few inches.
	//
	// Both branches converge below, so the announcement on this machine's screen
	// and the throttle and the password are one implementation for both harnesses.
	// The 404 stays a 404. Folding it into the shared reply below turned "there is
	// no tab to reach this through" into a 400, which is a different statement —
	// one says the request named something unreachable, the other says the send was
	// attempted and failed. A test caught it.
	// A cmux pane is about to be driven, so this is where the ability to drive one
	// belongs — after the target is known to be a cmux session.
	// A Codex session IN a cmux pane is typed into like any other — exactly what the
	// person at the machine would do, and the terminal panel shows it land. Measured
	// on a scratch Codex pane: 60 to 8,000 characters each arrived once and was
	// answered. `codex queue` stays for a Codex session with no pane to type into.
	const queued = target.agent === 'codex' && !target.workspace
	if (!queued && (await hostRefusal(res, target.host))) return
	const pane = paneOf(target)
	if (!queued && !pane) {
		return refuse(404, '{"error":"no such session, or it is not in a cmux tab"}')
	}
	const out = queued || !pane ? await askCodex(target.id, String(body.text ?? '')) : await ask(pane, String(body.text ?? ''))
	// Every send is announced on the machine's own screen. A remote caller
	// must not be able to act here invisibly.
	opts.onSend?.(target.proj, String(body.text ?? '').slice(0, 200), out.ok)
	// `note` rides along with a SUCCESS. The send did happen; what it needs is a
	// caveat, because a message that has been queued behind a background job looks
	// exactly like one that vanished, and looking like it vanished is what made
	// somebody send everything twice.
	// Recorded against the key on BOTH outcomes. A failed send that is retried with
	// the same key must not be attempted a second time either — the whole point is
	// that one composed message reaches the session at most once.
	return reply(out.ok ? 200 : 400, JSON.stringify(out.ok ? { ok: true, ...(target.deferred ? { note: target.deferred } : {}) } : { error: out.error }))
}

/**
 * Start a new session, in a directory this server chose.
 *
 * The most powerful call here: a session can edit files and run commands, so
 * being able to create one is being able to do both. It carries every guard
 * the send path does — control armed, loopback or tailnet only, throttled,
 * control password — plus one that only applies here: the directory must be
 * one `spawnable()` offered. A path taken from the request body would be
 * arbitrary code execution in a text field, and no amount of validation on a
 * string makes a client-supplied cwd safe.
 *
 * No prompt is passed. The session comes up empty and is typed into through
 * the same guarded path as every other message, which is also what lets Claude
 * Code name it from the conversation exactly as it does normally.
 */
export async function spawnRoute(c: Call) {
	const { req, res, addr, opts } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	// The host a new tab opens in (`spawn` uses the first), not "any host": unnamed, this
	// passed whenever ANY host answered — first host down, another up, was a pass and then a
	// failed spawn — and it asked every host's reach, a `herdr api snapshot` each request.
	if (await hostRefusal(res, firstHost().name)) return
	const waitCtl = controlLockedFor(addr)
	if (waitCtl > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitCtl / 1000)}s"}`)
	if (!controlAttempt(addr, req.headers['x-guildhall-control'] as string | undefined)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	let body: { dir?: string; resume?: string; create?: string }
	try {
		body = JSON.parse(await readBody(req))
	} catch {
		return send(res, 400, MIME['.json'], '{"error":"bad json"}')
	}
	// `create` makes a new project folder first and starts there. A name, not a
	// path — see createProject — and the folder it makes then has to pass the same
	// allowlist as any other, so this adds a way in only for a fresh empty repo.
	if (body.create !== undefined) {
		const made = createProject(String(body.create))
		if (!made.ok) return send(res, 400, MIME['.json'], JSON.stringify({ error: made.error }))
		body.dir = made.dir
		body.resume = undefined
	}
	/**
	 * `resume` reopens a session you closed instead of starting an empty one.
	 *
	 * The same endpoint and the same gate, because it is the same act: a process
	 * started in a directory this machine offered. What it is NOT is a second writer
	 * on a live conversation — and the browser's list cannot promise that, since it may
	 * be minutes old, two browsers may be open, or a tap may land twice. So it is asked
	 * again here: refused while a process holds the conversation, registered or still
	 * starting, or while one this server started is on its way up.
	 */
	const resume = body.resume ? String(body.resume) : undefined
	if (resume && stillOpen(resume)) return send(res, 409, MIME['.json'], '{"error":"that session is already open, or opening"}')
	const dir = String(body.dir ?? '')
	const created = body.create !== undefined
	// In a tab that is already there, at an idle shell: the one a closed session left
	// (resumableSeat), or for a new session the project's own tab (paneToStartIn). Otherwise
	// a new tab, as before. Never for a folder this request just made — it has no tab — and
	// never for one that cannot be typed safely, which `spawn` handles without typing.
	const seat = !typable(dir) ? undefined : resume ? resumableSeat(resume) : created ? undefined : paneToStartIn(dir)
	const typed = seat?.surface ? await startIn({ host: seat.host, workspace: seat.workspace, surface: seat.surface }, dir, resume ?? newSessionId(), !!resume) : null
	// Answered with the tab's workspace, as a spawn is: that is what the browser waits for.
	// Nothing typed — the pane was not there any more — is a new tab, as if none had been
	// found. Typed and failed is an error: the keys may have landed, so do not start a second.
	const inTab = typed?.ok ? seat : undefined
	const out: Result & { pane?: PaneRef } = inTab ? { ok: true, text: inTab.workspace } : typed?.typed ? typed : await spawn(dir, created ? path.basename(dir) : resume ? 'reopened' : 'new session', resume)
	if (out.ok && resume) reopening.set(resume, Date.now())
	// Not awaited: the trust prompt arrives half a minute later, long after this
	// reply. Only for a folder this request just made — see trustNew.
	// The pane the spawn made, not its workspace id: herdr presses no key into a ref that
	// names no pane, so with herdr first (the default off the Mac) the bare id left a new
	// project's trust prompt unanswered.
	if (out.ok && created) void trustNew(out.pane ?? out.text)
	// Announced on the machine's own screen like a send. Starting a session
	// remotely is possible; doing it unseen is not.
	const where = inTab ? ` in tab ${inTab.tab}` : ''
	opts.onSend?.(path.basename(dir), created ? 'started a new project' : resume ? `reopened a closed session${where}` : `started a new session${where}`, out.ok)
	return send(res, out.ok ? 200 : 400, MIME['.json'], JSON.stringify(out.ok ? { ok: true, workspace: out.text, surface: inTab?.surface, dir } : { error: out.error }))
}

/**
 * Conversations this server reopened, and when — until they show up as running.
 *
 * A reopened `claude` is invisible for a while: it writes nothing for ~22s, and a folder
 * prompt can hold it unregistered far longer. A second request in that gap passes every
 * other check and starts a second process on the same conversation.
 */
const reopening = new Map<string, number>()
const REOPENING = 2 * 60_000

function stillOpen(id: string) {
	const now = Date.now()
	for (const [k, at] of reopening) if (now - at > REOPENING) reopening.delete(k)
	return reopening.has(id) || liveSessions().some((s) => s.sessionId === id) || startingSessions().some((s) => s.id === id)
}

/**
 * An image to mention in a message — see upload.ts for why a path is the way in.
 *
 * Behind exactly the guards of /api/send: putting a file on this machine is
 * typing in all but name. The body is the raw image, not JSON or a multipart
 * form, so there is nothing to parse but the bytes themselves.
 */
export async function uploadRoute(c: Call) {
	const { req, res, addr, opts } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	const waitUp = controlLockedFor(addr)
	if (waitUp > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitUp / 1000)}s"}`)
	if (!controlAttempt(addr, req.headers['x-guildhall-control'] as string | undefined)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	const bytes = await readBytes(req)
	if (!bytes) return send(res, 413, MIME['.json'], `{"error":"image too large, the limit is ${MAX_UPLOAD / 1024 / 1024}MB"}`)
	const out = saveUpload(bytes)
	return send(res, out.ok ? 200 : 400, MIME['.json'], JSON.stringify(out.ok ? { ok: true, path: out.path } : { error: out.error }))
}

/**
 * A tap on one of the OTHER panes of a session's tab — see `click` in terminal/cmux/index.ts.
 *
 * The guards of /api/key, and two more. The pane must be one cmux lists in this
 * tab, never an id taken on trust; and it must not be the session's own pane. The
 * chat is driven by typing and the four keys, and a stray tap while reading it
 * should select text, not click whatever the TUI drew under the finger.
 */
export async function clickRoute(c: Call) {
	const { req, res, addr, opts, sessions } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	if (await hostRefusal(res)) return
	const waitClick = controlLockedFor(addr)
	if (waitClick > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitClick / 1000)}s"}`)
	if (!controlAttempt(addr, req.headers['x-guildhall-control'] as string | undefined)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	let body: { id?: string; pane?: string; row?: number; col?: number }
	try {
		body = JSON.parse(await readBody(req))
	} catch {
		return send(res, 400, MIME['.json'], '{"error":"bad json"}')
	}
	const target = sessions().find((s) => s.id === body.id)
	const own = target && paneOf(target)
	const host = own && hostOf(own.host)
	if (!target || !own || !host) return send(res, 404, MIME['.json'], '{"error":"no such session, or it is not in a cmux tab"}')
	const pane = target.panes?.find((p) => p.surface === body.pane && p.surface !== target.surface)
	if (!pane) return send(res, 404, MIME['.json'], '{"error":"no such pane beside this session"}')
	// Said plainly rather than faked: a terminal that cannot take a click is not sent one.
	if (!host.click) return send(res, 400, MIME['.json'], JSON.stringify({ error: `${host.name} cannot pass a click to a pane` }))
	if (await hostRefusal(res, own.host)) return
	const out = await host.click({ ...own, surface: pane.surface }, Number(body.row), Number(body.col))
	opts.onSend?.(target.proj, `clicked in ${pane.title.slice(0, 20)}`, out.ok)
	return send(res, out.ok ? 200 : 400, MIME['.json'], JSON.stringify(out.ok ? { ok: true } : { error: out.error }))
}

/**
 * Move the caret in a prompt, or confirm it.
 *
 * Claude Code asks its questions as a list you arrow through, and from a phone
 * there was no way to answer one — the moment a session most needs you was the
 * moment you could do least. Four keys only; see `press` in control.ts for why
 * that list is not longer.
 */
/**
 * "Fit to window" from a desktop browser: hold the session's terminal at the panel's
 * size while it is viewed, or let it go — see terminal/cmux/fit.ts for what it costs and how it is
 * always let go of.
 *
 * The guards of /api/key: it changes how a session is drawn everywhere, the Mac's own
 * pane included, so it is an act like a key press and not a read.
 */
export async function fitRoute(c: Call) {
	const { req, res, addr, opts, sessions } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	if (await hostRefusal(res)) return
	const waitFit = controlLockedFor(addr)
	if (waitFit > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitFit / 1000)}s"}`)
	if (!controlAttempt(addr, req.headers['x-guildhall-control'] as string | undefined)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	let body: { id?: string; on?: boolean; cols?: number; rows?: number }
	try {
		body = JSON.parse(await readBody(req))
	} catch {
		return send(res, 400, MIME['.json'], '{"error":"bad json"}')
	}
	const target = sessions().find((s) => s.id === body.id)
	const own = target && paneOf(target)
	const host = own && hostOf(own.host)
	// The pane itself, never the tab: a tab-only address is whichever pane is focused.
	if (!own || !host || !own.surface) return send(res, 404, MIME['.json'], '{"error":"no such session, or not one pane of a cmux tab"}')
	// Said plainly rather than faked: a host with no shared sizing has nothing to hold.
	if (!host.fit) return send(res, 400, MIME['.json'], JSON.stringify({ error: `${host.name} cannot fit a pane to this window` }))
	if (await hostRefusal(res, own.host)) return
	// The client is who asked — the address the throttle already keys on.
	const out = body.on ? await host.fit.on(own, addr, Number(body.cols), Number(body.rows)) : await host.fit.off(own, addr)
	return send(res, out.ok ? 200 : 400, MIME['.json'], JSON.stringify(out.ok ? { ok: true } : { error: out.error }))
}

export async function keyRoute(c: Call) {
	const { req, res, addr, opts, sessions } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	if (await hostRefusal(res)) return
	const waitKey = controlLockedFor(addr)
	if (waitKey > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitKey / 1000)}s"}`)
	if (!controlAttempt(addr, req.headers['x-guildhall-control'] as string | undefined)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	let body: { id?: string; key?: string }
	try {
		body = JSON.parse(await readBody(req))
	} catch {
		return send(res, 400, MIME['.json'], '{"error":"bad json"}')
	}
	const target = sessions().find((s) => s.id === body.id)
	const own = target && paneOf(target)
	if (!target || !own) return send(res, 404, MIME['.json'], '{"error":"no such session, or it is not in a cmux tab"}')
	if (await hostRefusal(res, own.host)) return
	const out = await pressKey(own, String(body.key ?? ''))
	// Announced like a send. A key that answers a prompt is a decision, and a
	// decision made from away must still be visible to whoever is here.
	opts.onSend?.(target.proj, `pressed ${String(body.key ?? '').slice(0, 12)}`, out.ok)
	return send(res, out.ok ? 200 : 400, MIME['.json'], JSON.stringify(out.ok ? { ok: true } : { error: out.error }))
}

/**
 * A new character for one session: `{ id }` → `{ ok, palette, hueShift }`.
 *
 * Behind the control gate like every act, but without the cmux check the others make:
 * nothing is typed, so a session's look can be changed while cmux is busy or away.
 * The new look reaches every client on the next poll, since they all draw what the
 * server says (data/looks.ts).
 */
export async function lookRoute(c: Call) {
	const { req, res, addr, opts, sessions } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	const wait = controlLockedFor(addr)
	if (wait > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(wait / 1000)}s"}`)
	if (!controlAttempt(addr, req.headers['x-guildhall-control'] as string | undefined)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	let body: { id?: string }
	try {
		body = JSON.parse(await readBody(req))
	} catch {
		return send(res, 400, MIME['.json'], '{"error":"bad json"}')
	}
	// "Waiting to start" rows (`starting-<pid>`) wear no look of their own; data.ts says why.
	const live = sessions().filter((s) => !s.id.startsWith('starting-'))
	const look = rerollLook(String(body.id ?? ''), live.map((s) => s.id))
	if (!look) return send(res, 404, MIME['.json'], '{"error":"no such session"}')
	return send(res, 200, MIME['.json'], JSON.stringify({ ok: true, ...look }))
}
