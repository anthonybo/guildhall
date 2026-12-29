/**
 * Plays the desktop film (B-50, src/desktop/film.ts) on a canvas. Runs from `start` to
 * `stop`; while the tab is hidden it holds no connection, so the PC stops capturing.
 */
import { FilmClock, Unpacker } from './filmclock.ts'

const PICTURE = 1
const NOTE = 3
const SLOW = 4

/** From a good line to a poor one: how much of the width, and pictures a second. */
const LEVELS = [
	{ part: 1, fps: 24 },
	{ part: 0.7, fps: 20 },
	{ part: 0.5, fps: 16 },
	{ part: 0.35, fps: 10 },
]
/** A line that could not keep up is tried again after this, and after twice as long each
 *  time it fails, so a phone on a poor line is not made to stutter every minute and a half. */
const BETTER_MS = 90_000
/** How often the size asked for is compared with the size on the page. */
const LOOK_MS = 400
const RETRY_MS = 1_500
/** The PC says something at least every second. */
const SILENT_MS = 8_000
/** Decoded pictures held at once; each is the whole screen, uncompressed. */
const MOST_HELD = 12

type Opts = {
	canvas: HTMLCanvasElement
	/** The address for a width and a rate; it is asked again when the answer changes. */
	url: (part: number, fps: number) => string
	headers: () => Record<string, string>
	/** What to write over the picture; '' for nothing. */
	say: (text: string) => void
	/** Refused: the film has stopped, and is not retried by itself. */
	refused: () => void
	/** A picture was drawn. */
	drawn: () => void
}

export class Film {
	private running = false
	private held: { at: number; image: ImageBitmap }[] = []
	private clock = new FilmClock()
	private level = 0
	private better = BETTER_MS
	private lowered = 0
	private one?: AbortController
	private raf = 0

	constructor(private o: Opts) {
		document.addEventListener('visibilitychange', () => {
			if (document.hidden) this.one?.abort()
		})
	}

	start() {
		if (this.running) return this.again()
		this.running = true
		this.raf = requestAnimationFrame(this.show)
		void this.run()
	}

	stop() {
		this.running = false
		cancelAnimationFrame(this.raf)
		this.one?.abort()
		this.drop()
	}

	/** Ask anew: another screen or size. */
	again() {
		this.one?.abort()
		this.drop()
	}

	private drop() {
		for (const p of this.held) p.image.close()
		this.held = []
	}

	private asked = () => this.o.url(LEVELS[this.level].part, LEVELS[this.level].fps)

	/** One loop, ever: `stop` and `start` in quick succession must not leave two. */
	private looping = false
	private async run() {
		if (this.looping) return
		this.looping = true
		const wait = (ms: number) => new Promise((done) => setTimeout(done, ms))
		while (this.running) {
			if (document.hidden) {
				await wait(200)
				continue
			}
			const one = (this.one = new AbortController())
			try {
				await this.read(one)
			} catch {
				if (this.running && !one.signal.aborted) {
					this.o.say('Could not reach guildhall.')
					await wait(RETRY_MS)
				}
			}
			one.abort()
		}
		this.looping = false
	}

	/** One answer. Left when the page wants another size, or the line cannot carry it. */
	private async read(one: AbortController) {
		const url = this.asked()
		let heard = performance.now()
		let silent = false
		const look = setInterval(() => {
			silent = performance.now() - heard > SILENT_MS
			if (silent || url !== this.asked()) one.abort()
		}, LOOK_MS)
		try {
			const res = await fetch(url, { headers: this.o.headers(), signal: one.signal })
			if (res.status === 401) {
				// Stop on a refusal, as the terminal does (termpass.ts): retrying a wrong
				// password on a timer is how a device locks itself out.
				this.stop()
				return this.o.refused()
			}
			if (!res.ok || !res.body) {
				const why = ((await res.json().catch(() => ({}))) as { error?: string }).error ?? `error ${res.status}`
				this.o.say(why)
				await new Promise((done) => setTimeout(done, RETRY_MS))
				return
			}
			const clock = (this.clock = new FilmClock(this.clock.slack))
			const bytes = new Unpacker()
			const reader = res.body.getReader()
			for (;;) {
				const { done, value } = await reader.read()
				if (done) return
				heard = performance.now()
				let slow = false
				for (const p of bytes.push(value)) {
					if (p.kind === SLOW) slow = true
					else if (p.kind === NOTE) {
						const why = new TextDecoder().decode(p.body)
						this.o.say(why === 'locked' ? 'The screen is locked, or an admin prompt is up.' : why)
					} else if (p.kind === PICTURE) {
						clock.came(p.at, performance.now())
						const image = await createImageBitmap(new Blob([p.body], { type: 'image/jpeg' }))
						if (one.signal.aborted) return image.close()
						this.held.push({ at: p.at, image })
						if (this.held.length > MOST_HELD) this.held.shift()!.image.close()
					}
				}
				if ((slow || clock.overloaded) && this.level < LEVELS.length - 1) {
					this.level++
					this.lowered = performance.now()
					return
				}
				if (this.level && performance.now() - this.lowered > this.better) {
					this.level--
					this.lowered = performance.now()
					this.better *= 2
					return
				}
			}
		} catch (e) {
			// Our own abort for silence is a lost line; the others are not worth a word.
			if (silent) this.o.say('Could not reach guildhall.')
			throw e
		} finally {
			clearInterval(look)
		}
	}

	private show = () => {
		if (!this.running) return
		this.raf = requestAnimationFrame(this.show)
		const due = this.clock.due(performance.now())
		let next: ImageBitmap | undefined
		while (this.held.length && this.held[0].at <= due) {
			next?.close()
			next = this.held.shift()!.image
		}
		if (!next) return
		const c = this.o.canvas
		if (c.width !== next.width || c.height !== next.height) {
			c.width = next.width
			c.height = next.height
		}
		c.getContext('2d')!.drawImage(next, 0, 0)
		next.close()
		this.o.say('')
		this.o.drawn()
	}
}
