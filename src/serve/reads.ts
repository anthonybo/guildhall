/**
 * The routes that read a session's insides: its screen, its whole conversation, the
 * commands it would take, and the folders and closed sessions a new one can start from.
 *
 * Read-only, and still behind the control token rather than the view passcode. Each
 * says why on its own route; the short version is that these disclose far more than
 * the summaries the room is built from.
 */
import crypto from 'node:crypto'
import fs from 'node:fs'
import zlib from 'node:zlib'
import { controlLockedFor, controlReachable } from '../controlauth.ts'
import { controlPasses } from './grants.ts'
import { hostOf, paneOf } from '../terminal/index.ts'
// Through the agent list, so a session's history comes from whichever harness it is.
import { historyAfter, historyPage, imageAt } from '../agents/index.ts'
import { yourMessages } from '../data/mine.ts'
import { pastedImage, shownImage, thumbImage } from '../data/shown.ts'
import { commands } from '../data/commands.ts'
import { closedSessions } from '../data/closed.ts'
import { spawnable } from '../data/projects.ts'
import { type Call, MIME, hostRefusal, send } from './http.ts'

/**
 * What a session's terminal is showing right now.
 *
 * Behind the control token rather than the view passcode, even though it
 * only reads. A screen is scrollback — source, command output, whatever a
 * session has printed — which is a far larger disclosure than the summaries
 * the rest of this serves, and it should not come with a four-digit code.
 */
export async function screenRoute(c: Call) {
	const { req, res, url, addr, opts, sessions } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	if (await hostRefusal(res)) return
	const waitCtl = controlLockedFor(addr)
	if (waitCtl > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitCtl / 1000)}s"}`)
	if (!controlPasses(c)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	const target = sessions().find((s) => s.id === url.searchParams.get('id'))
	const own = target && paneOf(target)
	const host = own && hostOf(own.host)
	if (!target || !own || !host) return send(res, 404, MIME['.json'], '{"error":"no such session, or it is not in a cmux tab"}')
	// The check above passes if ANY host can be driven; this one is the session's own.
	if (await hostRefusal(res, own.host)) return
	// The styled grid, not flattened text: a TUI is colour and position, and
	// plain text throws both away. cmux hands back JSON already, so this is
	// passed through rather than re-encoded.
	// The session's own pane, or another pane of the same tab when asked — only one
	// cmux listed for this tab, never an id taken on trust. Viewing only: sends and
	// keys always go to the session's own pane.
	const asked = url.searchParams.get('pane')
	const other = asked ? target.panes?.find((p) => p.surface === asked) : undefined
	if (asked && !other) return send(res, 404, MIME['.json'], '{"error":"no such pane in this tab"}')
	// A pane opened while its tab was off screen has cmux's default size until the tab is
	// drawn (terminal/cmux/reveal.ts). Not waited for: this read answers with what is there
	// now, and the next poll gets the real size. A host that needs no such thing has none.
	if (other) void host.reveal?.({ ...own, surface: other.surface })
	const out = await host.grid({ ...own, surface: other?.surface ?? target.surface })
	if (!out.ok) return send(res, 400, MIME['.json'], JSON.stringify({ error: out.error }))
	// Do not send a screen that has not changed.
	//
	// This grid is 68KB — measured, from a real cmux pane — and it went over the
	// wire every two seconds whether or not a single character had moved. On a
	// phone that is 34KB/s, continuously, to watch a session that is thinking.
	//
	// Worse than the bytes is what they occupy: at 40KB/s a read takes 2.1s
	// against a 2s poll, so reads overlap, and a browser allows six connections
	// to one host — one of which is permanently the event stream. Overlapping
	// reads eat the rest, and then a send has nowhere to go and simply waits.
	// That is the reported "I pressed Send and nothing happened".
	//
	// The same lesson as the stream's push guard, one layer down: compute it if
	// you must, but do not SEND what nobody needs. An idle terminal now costs a
	// couple of hundred bytes a poll instead of 68KB.
	const tag = screenTag(out.text)
	if (req.headers['if-none-match'] === tag) {
		res.writeHead(304, { etag: tag, 'cache-control': 'no-store' }).end()
		return
	}
	// Compressed. The grid is JSON that repeats itself — measured, a 51.4KB screen
	// gzips to 3.8KB in 5ms — and it was going to a phone raw, every two seconds.
	// That was most of why switching panes or tapping a backlog took seconds to show.
	if (/\bgzip\b/.test(String(req.headers['accept-encoding'] ?? ''))) {
		res.writeHead(200, { 'content-type': MIME['.json'], 'cache-control': 'no-store', etag: tag, 'content-encoding': 'gzip', vary: 'accept-encoding' }).end(zlib.gzipSync(out.text, { level: 6 }))
		return
	}
	res.writeHead(200, { 'content-type': MIME['.json'], 'cache-control': 'no-store', etag: tag }).end(out.text)
	return
}

/**
 * A session's conversation, older than `before`, newest last.
 *
 * The terminal view can never show this. Claude Code draws on the alternate
 * screen and Ghostty hardcodes `scrollback-limit = 0` there, so the lines are
 * gone before cmux sees them — every Claude pane here reports
 * `scrollback_rows: 0` against 115 for a plain shell. Rebuilding it from polled
 * screens was tried and measured, and does not work; see MISTAKES.md.
 *
 * Behind the control token, exactly like `/api/screen` and for a stronger
 * version of the same reason: a screen is what a session is showing now, and
 * this is everything it has ever said.
 */
export async function transcriptRoute(c: Call) {
	const { res, url, addr, opts, sessions } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	const waitT = controlLockedFor(addr)
	if (waitT > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitT / 1000)}s"}`)
	if (!controlPasses(c)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	const id = url.searchParams.get('id') ?? ''
	if (!sessions().some((s) => s.id === id)) return send(res, 404, MIME['.json'], '{"error":"no such session"}')
	// Every message you typed, for the "You" list — see data/mine.ts.
	if (url.searchParams.get('mine') !== null) {
		const items = await yourMessages(id)
		if (!items) return send(res, 404, MIME['.json'], '{"error":"no transcript on disk for that session"}')
		return send(res, 200, MIME['.json'], JSON.stringify({ items }))
	}
	// What was written since the view last looked — see historyAfter.
	const since = url.searchParams.get('after')
	if (since !== null) {
		const after = Number(since)
		if (!Number.isInteger(after) || after < 0) return send(res, 400, MIME['.json'], '{"error":"bad cursor"}')
		const fresh = historyAfter(id, after)
		if (!fresh) return send(res, 404, MIME['.json'], '{"error":"no transcript on disk for that session"}')
		return send(res, 200, MIME['.json'], JSON.stringify(fresh))
	}
	const raw = url.searchParams.get('before')
	// A junk cursor must not become `NaN` and read as "from the end" — that would
	// silently restart the paging and loop the same page forever.
	const before = raw === null ? undefined : Number(raw)
	if (before !== undefined && !Number.isInteger(before)) return send(res, 400, MIME['.json'], '{"error":"bad cursor"}')
	const page = historyPage(id, before)
	if (!page) return send(res, 404, MIME['.json'], '{"error":"no transcript on disk for that session"}')
	return send(res, 200, MIME['.json'], JSON.stringify(page))
}

/**
 * A picture the session's terminal is drawing, by the file name printed above it —
 * see data/shown.ts for why it has to be found this way and what is refused.
 *
 * The guards of `/api/transcript`: this is a file off the machine, and the lookup reads
 * the transcript to find it.
 */
export async function imageRoute(c: Call) {
	const { res, url, addr, opts, sessions } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	const waitI = controlLockedFor(addr)
	if (waitI > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitI / 1000)}s"}`)
	if (!controlPasses(c)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	const id = url.searchParams.get('id') ?? ''
	if (!sessions().some((s) => s.id === id)) return send(res, 404, MIME['.json'], '{"error":"no such session"}')
	// `pasted=N`: a picture sent with a message, shown on screen only as `[Image #N]`. Served
	// from the record by the History screen's reader (imageAt), never from a path.
	const pasted = url.searchParams.get('pasted')
	if (pasted !== null) {
		const ref = /^[1-9][0-9]{0,5}$/.test(pasted) ? pastedImage(id, Number(pasted)) : null
		const got = ref ? imageAt(id, ref) : null
		if (!got) return send(res, 404, MIME['.json'], '{"error":"no image by that number in this session"}')
		return send(res, 200, got.type, got.bytes)
	}
	// `thumb=RRGGBB`: one of Claude Code's own thumbnails, which carry an id and no name.
	const thumb = url.searchParams.get('thumb')
	if (thumb !== null) {
		const target = sessions().find((s) => s.id === id)!
		const own = paneOf(target)
		const host = own && hostOf(own.host)
		const grid = async () => {
			if (!own || !host) return null
			const r = await host.grid({ ...own, surface: target.surface })
			return r.ok ? r.text : null
		}
		const ref = /^[0-9A-F]{6}$/.test(thumb) ? await thumbImage(id, thumb, grid) : null
		const got = ref ? imageAt(id, ref) : null
		if (!got) return send(res, 404, MIME['.json'], '{"error":"which picture that is could not be told"}')
		return send(res, 200, got.type, got.bytes)
	}
	const hit = shownImage(id, url.searchParams.get('name') ?? '')
	if (!hit) return send(res, 404, MIME['.json'], '{"error":"no image by that name in this session"}')
	let bytes: Buffer
	try {
		bytes = fs.readFileSync(hit.file)
	} catch {
		return send(res, 404, MIME['.json'], '{"error":"the image is gone"}')
	}
	return send(res, 200, hit.type, bytes)
}

/**
 * An image out of a session's conversation, by the reference its history page gave —
 * see `imageAt`. The guards of `/api/transcript`, whose file this is read from.
 */
export async function historyImageRoute(c: Call) {
	const { res, url, addr, opts, sessions } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	const waitH = controlLockedFor(addr)
	if (waitH > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitH / 1000)}s"}`)
	if (!controlPasses(c)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	const id = url.searchParams.get('id') ?? ''
	if (!sessions().some((s) => s.id === id)) return send(res, 404, MIME['.json'], '{"error":"no such session"}')
	const hit = imageAt(id, url.searchParams.get('ref') ?? '')
	if (!hit) return send(res, 404, MIME['.json'], '{"error":"no image there"}')
	return send(res, 200, hit.type, hit.bytes)
}

/**
 * The slash commands this session would accept.
 *
 * Behind the control token because it exists to be typed with, and because it
 * names your skills and your project's own commands. Read on demand — this is
 * reached when somebody opens the picker, not on any poll.
 *
 * A session id is optional. Without one the answer is what is available
 * everywhere; with one it also includes that project's own commands, which are
 * the ones that would actually run there.
 */
export async function commandsRoute(c: Call) {
	const { res, url, addr, opts, sessions } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	const waitCmd = controlLockedFor(addr)
	if (waitCmd > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(waitCmd / 1000)}s"}`)
	if (!controlPasses(c)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	const forId = url.searchParams.get('id')
	const cwd = forId ? sessions().find((s) => s.id === forId)?.cwd : undefined
	return send(res, 200, MIME['.json'], JSON.stringify({ commands: commands(cwd) }))
}

/** Directories a session can be started in. Behind the control token because
 *  it is only useful to something that can spawn, and it names your folders. */
export async function projectsRoute(c: Call) {
	const { res, addr, opts } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	if (await hostRefusal(res)) return
	// The lockout first, as every other control route does: without it a locked address
	// was told 401, which reads as "wrong password" rather than "wait".
	const wait = controlLockedFor(addr)
	if (wait > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(wait / 1000)}s"}`)
	if (!controlPasses(c)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	return send(res, 200, MIME['.json'], JSON.stringify({ projects: spawnable() }))
}

/**
 * Sessions you closed, which you can open again.
 *
 * Behind the control gate like `/api/projects`, and for a stronger reason than that
 * one: this lists the directories and opening prompts of past work, which is the
 * kind of thing that has no business being readable by anyone who can reach the
 * port. The list itself changes nothing — reopening goes through `/api/spawn`.
 */
export async function closedRoute(c: Call) {
	const { res, addr, opts } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}')
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}')
	if (await hostRefusal(res)) return
	// The lockout first, as every other control route does: without it a locked address
	// was told 401, which reads as "wrong password" rather than "wait".
	const wait = controlLockedFor(addr)
	if (wait > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(wait / 1000)}s"}`)
	if (!controlPasses(c)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}')
	return send(res, 200, MIME['.json'], JSON.stringify({ closed: closedSessions() }))
}

/**
 * A fingerprint of what a screen will actually DRAW.
 *
 * Not a hash of the reply, which was the obvious thing and would never once have
 * matched. Two reads of a terminal nobody has touched differ in exactly two
 * fields — `render_revision` and `terminal_theme_revision`, cmux's own
 * bookkeeping counters, which tick regardless — while every field the browser
 * draws from is byte-identical. Hashing the envelope would have shipped a
 * conditional request that could not fire, and looked like a saving.
 *
 * So the fingerprint covers exactly the six fields `paint()` reads and nothing
 * else. Anything cmux adds later is ignored by default, which is the safe
 * direction for a cache key: a new field that should have busted it costs a
 * missed repaint on an otherwise identical screen, where including everything
 * costs the whole optimisation.
 *
 * Falls back to the raw text if the reply is not what we expect. A screen that
 * cannot be parsed is still a screen that must be delivered.
 */
export function screenTag(text: string) {
	let key = text
	try {
		const g = JSON.parse(text).render_grid
		if (g) key = JSON.stringify([g.rows, g.columns, g.styles, g.row_spans, g.terminal_foreground, g.terminal_background])
	} catch {}
	return `"${crypto.createHash('sha1').update(key).digest('base64url').slice(0, 22)}"`
}
