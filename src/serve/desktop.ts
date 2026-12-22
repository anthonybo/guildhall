/**
 * The desktop view's routes (B-07): which screens there are, and a picture of one.
 *
 * Behind exactly the gate a terminal screen is (reads.ts `screenRoute`): control on,
 * reached from this machine or its tailnet, not locked out, and the control password
 * or a live grant. A desktop shows at least everything a terminal does, so it must
 * never come with less than a terminal asks. Not the cmux/herdr check: the desktop
 * does not go through a terminal host.
 *
 * The browser fetches the next picture when the last has arrived, so a slow phone
 * gets fewer, never a backlog, and an unchanged screen is a 304 with no body.
 */
import { controlLockedFor, controlReachable } from '../controlauth.ts'
import { Feed, parseCrop } from '../desktop/feed.ts'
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

export async function desktopFrameRoute(c: Call) {
	if (refused(c)) return
	const { req, res, url } = c
	const screen = Number(url.searchParams.get('screen') ?? 0)
	const width = Number(url.searchParams.get('w') ?? 960)
	if (!Number.isInteger(screen) || screen < -1 || screen > 16) return send(res, 400, MIME['.json'], '{"error":"no such screen"}')
	const part = url.searchParams.get('crop')
	const crop = part === null ? undefined : parseCrop(part)
	if (part !== null && !crop) return send(res, 400, MIME['.json'], '{"error":"no such part of the screen"}')
	const f = await theFeed().frame(screen, width, crop)
	if (!f.ok) return send(res, 503, MIME['.json'], JSON.stringify({ error: f.why }))
	if (req.headers['if-none-match'] === f.tag) {
		res.writeHead(304, { etag: f.tag, 'cache-control': 'no-store' }).end()
		return
	}
	// Said back, so an app can tell this from an older server, which ignores `crop` and
	// answers with the whole screen.
	const cropped = crop ? { 'x-desktop-crop': part ?? '' } : {}
	res.writeHead(200, { 'content-type': 'image/jpeg', 'content-length': f.jpeg.length, etag: f.tag, 'cache-control': 'no-store', ...cropped }).end(f.jpeg)
}
