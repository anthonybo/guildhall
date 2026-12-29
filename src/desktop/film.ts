/**
 * The desktop as a film (B-50): one long answer that carries picture after picture, for
 * the browser's desktop view.
 *
 * One request per picture showed two or three a second: each waited for the way there and
 * back, and then for a fixed pause. Here the next picture is taken as soon as the last has
 * left, so the way there costs a delay once instead of once per picture.
 *
 * JPEGs, not a video codec: guildhall is usually opened over plain http on a tailnet, and
 * browsers offer `VideoDecoder` only in a secure context.
 *
 * What keeps it cheap is what kept the single pictures cheap: they come from the same Feed,
 * so viewers share them, nothing runs until someone looks, and a still screen is neither
 * encoded nor sent, and is looked at less often the longer it stays still.
 *
 * On the wire, over and over: length (u32), when it was taken in ms (f64), kind (u8), all
 * big-endian, then that many bytes. web/filmclock.ts reads it.
 */
import type { Frame } from './feed.ts'

export const PICTURE = 1
/** Nothing changed; the connection is alive. */
export const BEAT = 2
/** There is no picture, and the body says why ("locked"). */
export const NOTE = 3
/** The line does not carry this: ask again for smaller pictures. Only this side can tell. It
 *  waits for each picture to leave, so to the viewer a slow line looks like a screen on
 *  which little happens (measured: 1920px over 1.5 MB/s came 6 a second, none of them late). */
export const SLOW = 4

export const MOST_FPS = 30
const BEAT_MS = 1_000
/** While there is no picture to take: the lock screen, a helper that failed to start. */
const NONE_MS = 1_000
/** Slow: more than half of this long went into waiting for pictures to leave. */
export const LINE_MS = 2_000

/** How long one answer lasts. The page asks again at once, so nobody sees it, but a changed
 *  password or a revoked grant ends the film within a minute rather than never. */
export const FILM_MS = 60_000

export function packet(kind: number, at: number, body: Uint8Array = new Uint8Array(0)): Buffer {
	const head = Buffer.alloc(13)
	head.writeUInt32BE(body.length, 0)
	head.writeDoubleBE(at, 4)
	head[12] = kind
	return Buffer.concat([head, body])
}

/** The pause between two looks at the screen after `still` looks that found nothing new.
 *  Every look costs a scale-copy whatever it finds (12 cpu-ms at 640px, 29 at 1920,
 *  measured), so a desktop nobody touches falls to two looks a second. */
export const pause = (still: number, gap: number) => (still < 30 ? gap : Math.max(gap, still < 60 ? 150 : 500))

export type FilmOpts = {
	grab: () => Promise<Frame>
	/** Resolves once the bytes have left, so a slow viewer gets fewer pictures, not a queue. */
	send: (b: Buffer) => Promise<void>
	alive: () => boolean
	fps: number
	now?: () => number
	wait?: (ms: number) => Promise<void>
}

export async function film({ grab, send, alive, fps, now = Date.now, wait = (ms) => new Promise((done) => setTimeout(done, ms)) }: FilmOpts) {
	const gap = 1000 / fps
	const end = now() + FILM_MS
	let tag = ''
	let still = 0
	let said = now()
	let since = now()
	let waited = 0
	while (alive() && now() < end) {
		const at = now()
		const f = await grab()
		if (!alive()) return
		if (!f.ok) {
			tag = ''
			still = 0
			await send(packet(NOTE, at, Buffer.from(f.why)))
			said = now()
			await wait(NONE_MS)
			continue
		}
		if (f.tag !== tag) {
			tag = f.tag
			still = 0
			const before = now()
			await send(packet(PICTURE, at, f.jpeg))
			said = now()
			waited += said - before
		} else {
			still++
			if (now() - said >= BEAT_MS) {
				await send(packet(BEAT, at))
				said = now()
			}
		}
		if (now() - since >= LINE_MS) {
			if (waited > (now() - since) / 2) await send(packet(SLOW, at))
			since = now()
			waited = 0
		}
		const left = at + pause(still, gap) - now()
		if (left > 0) await wait(left)
	}
}
