/**
 * The desktop view's routes (B-07): which screens there are, and a picture of one.
 *
 * Behind exactly the gate a terminal screen is (reads.ts `screenRoute`): control on,
 * reached from this machine or its tailnet, not locked out, and the control password
 * or a live grant. A desktop shows at least everything a terminal does, so it must
 * never come with less than a terminal asks. Not the cmux/herdr check: the desktop
 * does not go through a terminal host.
 *
 * Two ways to watch. The browser reads one long answer with picture after picture
 * (`/api/desktop/stream`, B-50, desktop/film.ts). The iPhone app asks for one at a time
 * (`/api/desktop/frame`), the next when the last has arrived. Either way a slow phone gets
 * fewer, never a backlog, and an unchanged screen costs no picture.
 */
import { controlLockedFor, controlReachable } from '../controlauth.ts'
import { Feed, parseCrop } from '../desktop/feed.ts'
import { MOST_FPS, film } from '../desktop/film.ts'
import { startHelper } from '../desktop/helper.ts'
import { controlPasses } from './grants.ts'
import { type Call, MIME, send } from './http.ts'

let feed: Feed | undefined
/** Made on first use, so a server nobody watches has not even constructed one. */
export const theFeed = () => (feed ??= new Feed(() => startHelper()))

/** The terminal gate. Sends the refusal and says so; also used by procs.ts. */
export function refused(c: Call): boolean {
	const { res, addr, opts } = c
	if (!opts.control?.()) return send(res, 403, MIME['.json'], '{"error":"control is off"}'), true
	if (!controlReachable(addr)) return send(res, 403, MIME['.json'], '{"error":"control is loopback or tailnet only"}'), true
	const wait = controlLockedFor(addr)
	if (wait > 0) return send(res, 429, MIME['.json'], `{"error":"too many wrong tries, wait ${Math.ceil(wait / 1000)}s"}`), true
	if (!controlPasses(c)) return send(res, 401, MIME['.json'], '{"error":"wrong control password"}'), true
	return false
}

export async function desktopScreensRoute(c: Call) {
	if (refused(c)) return
	const screens = await theFeed().screens()
	if (typeof screens === 'string') return send(c.res, 503, MIME['.json'], JSON.stringify({ error: screens }))
	send(c.res, 200, MIME['.json'], JSON.stringify({ screens }))
}

/** What to show, from the address: the same for one picture and for the film. Sends the
 *  refusal itself when the address makes no sense. */
function wanted({ res, url }: Call) {
	const screen = Number(url.searchParams.get('screen') ?? 0)
	const width = Number(url.searchParams.get('w') ?? 960)
	if (!Number.isInteger(screen) || screen < -1 || screen > 16) return void send(res, 400, MIME['.json'], '{"error":"no such screen"}')
	const part = url.searchParams.get('crop')
	const crop = part === null ? undefined : parseCrop(part)
	if (part !== null && !crop) return void send(res, 400, MIME['.json'], '{"error":"no such part of the screen"}')
	// Said back, so an app can tell this from an older server, which ignores `crop` and
	// answers with the whole screen.
	return { screen, width, crop, cropped: crop ? { 'x-desktop-crop': part ?? '' } : {} }
}

export async function desktopFrameRoute(c: Call) {
	if (refused(c)) return
	const { req, res } = c
	const w = wanted(c)
	if (!w) return
	const f = await theFeed().frame(w.screen, w.width, w.crop)
	if (!f.ok) return send(res, 503, MIME['.json'], JSON.stringify({ error: f.why }))
	if (req.headers['if-none-match'] === f.tag) {
		res.writeHead(304, { etag: f.tag, 'cache-control': 'no-store' }).end()
		return
	}
	res.writeHead(200, { 'content-type': 'image/jpeg', 'content-length': f.jpeg.length, etag: f.tag, 'cache-control': 'no-store', ...w.cropped }).end(f.jpeg)
}

export async function desktopStreamRoute(c: Call) {
	if (refused(c)) return
	const { req, res, url, opts } = c
	const w = wanted(c)
	if (!w) return
	const asked = Number(url.searchParams.get('fps') ?? 24)
	const fps = Math.min(MOST_FPS, Math.max(1, Number.isFinite(asked) ? asked : 24))
	res.writeHead(200, { 'content-type': 'application/octet-stream', 'cache-control': 'no-store, no-transform', 'x-accel-buffering': 'no', ...w.cropped })
	if (req.method === 'HEAD') return void res.end()
	// Each picture goes out now, not when the next one fills a packet.
	res.socket?.setNoDelay(true)
	// A viewer that vanishes while a picture is waiting to leave never drains; `close` ends
	// that wait too.
	let gone = res.destroyed
	let left: (() => void) | undefined
	const go = () => {
		left?.()
		left = undefined
	}
	res.on('drain', go)
	res.on('close', () => {
		gone = true
		go()
	})
	await film({
		// Half the gap, so two viewers a few ms apart share a picture and one viewer never
		// gets its own last one back.
		grab: () => theFeed().frame(w.screen, w.width, w.crop, 500 / fps),
		send: (b) => (gone || res.write(b) ? Promise.resolve() : new Promise((done) => (left = done))),
		// Asked before every picture: control switched off closes the film at once.
		alive: () => !gone && !!opts.control?.(),
		fps,
	})
	res.end()
}
