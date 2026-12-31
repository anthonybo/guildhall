/**
 * The desktop feed (B-07): pictures of this computer's screens, for the browser's
 * desktop view. View-only.
 *
 * The rule it is built around is the owner's: watching must not lag the machine, and
 * not watching must cost nothing. So:
 *
 * - **Nothing runs until someone looks.** The capture helper is started by the first
 *   request and stopped `IDLE_MS` after the last one. A closed view, a hidden tab and
 *   a phone that went to sleep all stop asking, so they all stop it.
 * - **It dies with guildhall.** The helper exits when its stdin closes, and a server
 *   that exits for any reason (Quit, a crash, TerminateProcess) closes it. The `exit`
 *   hook below is the belt to that pair of braces.
 * - **Viewers share frames.** One picture per screen and width per `MIN_GAP_MS`,
 *   however many tabs ask, so a second viewer costs bytes, not captures.
 * - **A still screen is not re-encoded.** The helper hashes the scaled pixels and
 *   answers "same", and the server answers the browser 304 with no body.
 *
 * The helper is per platform (windows/desktop/Capture.cs on Windows); this file only
 * speaks its protocol, so it is tested with a fake.
 */

export type Screen = { i: number; x: number; y: number; w: number; h: number; primary: boolean }
export type Frame = { ok: true; jpeg: Buffer; tag: string } | { ok: false; why: string }

/** The child process, as much of it as the feed uses. */
export type Helper = {
	stdin: { write(s: string): unknown; end(): unknown }
	stdout: { on(ev: 'data', f: (b: Buffer) => void): unknown }
	on(ev: 'exit', f: () => void): unknown
	kill(): unknown
	pid?: number
}

/** Stopped this long after the last request. Long enough to ride out a poll gap and a
 *  screen switch, short enough that closing the view frees the machine at once. */
export const IDLE_MS = 10_000
/** At most one capture per screen and width this often (about 3 a second), however many
 *  ask for single pictures. The film sets its own, shorter gap; it shares pictures too. */
export const MIN_GAP_MS = 300
/** A helper that has not answered in this long is stuck, and is killed. */
const REPLY_MS = 5_000

/** Widths come in steps, so a resized window does not mint a new cache key per pixel. */
export const stepWidth = (w: number) => Math.min(3840, Math.max(320, Math.ceil((Number.isFinite(w) ? w : 960) / 160) * 160))

/** A part of a screen, in ten-thousandths of its width and height, so a viewer needs no
 *  idea of the screen's size in pixels (B-40). */
export type Crop = { x: number; y: number; w: number; h: number }

/** `x,y,w,h` from a request, or undefined when it is not a part of a screen. */
export function parseCrop(s: string): Crop | undefined {
	if (!/^\d{1,5}(,\d{1,5}){3}$/.test(s)) return undefined
	const [x, y, w, h] = s.split(',').map(Number)
	return w > 0 && h > 0 && x + w <= 10_000 && y + h <= 10_000 ? { x, y, w, h } : undefined
}

/** Crops kept at once. Every pan is a new one, and each holds a JPEG, so they cannot
 *  pile up the way the few whole-screen sizes safely can. */
const CROPS_KEPT = 4

/** Every feed, so one exit hook stops them all (one hook per feed would pile up in tests). */
const live = new Set<Feed>()
process.once('exit', () => {
	for (const f of live) f.stop()
})

type Reply = { type: string; body: Buffer }
type Pending = { line: string; done: (r: Reply) => void; fail: (e: Error) => void }

export class Feed {
	private child?: Helper
	private starting?: Promise<Helper | string>
	private gen = 0
	private buf = Buffer.alloc(0)
	private queue: Pending[] = []
	private busy?: Pending
	private replyTimer?: NodeJS.Timeout
	private idleTimer?: NodeJS.Timeout
	private seq = 0
	/** The last answer per "screen:width", and when it was asked for. `good` is the last one
	 *  that was a picture: after a lock the helper says "same" about that, not the refusal. */
	private cache = new Map<string, { at: number; frame?: Frame; good?: Frame; pending?: Promise<Frame> }>()

	constructor(
		/** Starts the helper, or says why this computer cannot. */
		private start: () => Promise<Helper | string>,
		private now: () => number = Date.now,
	) {
		live.add(this)
	}

	get running() {
		return !!this.child
	}

	/** The helper's pid while it runs, so it can be refused as a target. */
	get pid() {
		return this.child?.pid
	}

	/** Any helper command that answers JSON: its parsed answer, or why not. */
	async json<T>(line: string): Promise<{ ok: true; value: T } | { ok: false; why: string }> {
		const r = await this.ask(line).catch((e: Error) => ({ type: 'E', body: Buffer.from(e.message) }))
		if (r.type !== 'J') return { ok: false, why: r.body.toString() || 'the desktop helper failed' }
		try {
			return { ok: true, value: JSON.parse(r.body.toString()) as T }
		} catch {
			return { ok: false, why: 'the desktop helper sent an unreadable answer' }
		}
	}

	async screens(): Promise<Screen[] | string> {
		const r = await this.ask('screens').catch((e: Error) => ({ type: 'E', body: Buffer.from(e.message) }))
		if (r.type !== 'J') return r.body.toString() || 'the capture helper failed'
		try {
			return JSON.parse(r.body.toString()) as Screen[]
		} catch {
			return 'the capture helper sent an unreadable list'
		}
	}

	/** `gap`: how old a shared picture may be. A film (film.ts) asks for fresher ones. */
	frame(screen: number, width: number, crop?: Crop, gap = MIN_GAP_MS): Promise<Frame> {
		const w = stepWidth(width)
		const part = crop && `${crop.x} ${crop.y} ${crop.w} ${crop.h}`
		const key = `${Math.trunc(screen)}:${w}${part ? `:${part}` : ''}`
		const hit = this.cache.get(key)
		const t = this.now()
		if (hit?.pending) return hit.pending
		if (hit?.frame && t - hit.at < gap) {
			this.touch()
			return Promise.resolve(hit.frame)
		}
		// Quality falls with size less than bytes rise with it: a full-screen view gets a
		// little more, a corner view as little as still reads. A crop is someone reading
		// text, which is what JPEG smears first.
		const q = part ? 85 : w <= 960 ? 60 : 70
		const pending = this.ask(`grab ${Math.trunc(screen)} ${w} ${q}${part ? ` h ${part}` : ''}`).then(
			(r): Frame => {
				// "Same" is only an answer when there is a picture to repeat; the cache is
				// cleared with the helper, so the pair cannot disagree.
				if (r.type === 'S' && hit?.good) return hit.good
				if (r.type === 'I') return { ok: true, jpeg: r.body, tag: `"d${this.gen}-${++this.seq}"` }
				return { ok: false, why: r.body.toString() || 'the capture helper failed' }
			},
			(e: Error): Frame => ({ ok: false, why: e.message }),
		)
		// Deleted first, so the map's order is oldest capture first. The helper remembers
		// only its latest crop, so one dropped here can never be answered "same".
		this.cache.delete(key)
		this.cache.set(key, { at: t, frame: hit?.frame, good: hit?.good, pending })
		if (part) {
			const crops = [...this.cache].filter(([k, v]) => k.split(':').length > 2 && !v.pending)
			for (const [k] of crops.slice(0, Math.max(0, crops.length + 1 - CROPS_KEPT))) this.cache.delete(k)
		}
		void pending.then((frame) => {
			if (this.cache.get(key)?.pending === pending) this.cache.set(key, { at: t, frame, good: frame.ok ? frame : hit?.good })
		})
		return pending
	}

	/** Stops the helper now. Closing stdin is the polite way; the kill is for one that
	 *  does not listen. */
	stop() {
		clearTimeout(this.idleTimer)
		clearTimeout(this.replyTimer)
		const child = this.child
		this.child = undefined
		this.cache.clear()
		this.buf = Buffer.alloc(0)
		const failed = [...(this.busy ? [this.busy] : []), ...this.queue]
		this.busy = undefined
		this.queue = []
		for (const p of failed) p.fail(new Error('the capture helper stopped'))
		if (!child) return
		try {
			child.stdin.end()
		} catch {}
		setTimeout(() => {
			try {
				child.kill()
			} catch {}
		}, 2_000).unref()
	}

	private touch() {
		clearTimeout(this.idleTimer)
		this.idleTimer = setTimeout(() => this.stop(), IDLE_MS)
		this.idleTimer.unref()
	}

	private async ask(line: string): Promise<Reply> {
		this.touch()
		if (!this.child) {
			// One start for every request that arrives while it is under way.
			this.starting ??= this.start().finally(() => (this.starting = undefined))
			const started = await this.starting
			if (typeof started === 'string') throw new Error(started)
			if (!this.child) this.attach(started)
		}
		return new Promise((done, fail) => {
			this.queue.push({ line, done, fail })
			this.next()
		})
	}

	private attach(child: Helper) {
		this.child = child
		const gen = ++this.gen
		child.stdout.on('data', (b) => {
			if (this.gen !== gen) return
			this.buf = Buffer.concat([this.buf, b])
			this.drain()
		})
		child.on('exit', () => {
			if (this.gen === gen && this.child) this.stop()
		})
	}

	private next() {
		if (this.busy || !this.child) return
		const p = this.queue.shift()
		if (!p) return
		this.busy = p
		this.replyTimer = setTimeout(() => this.stop(), REPLY_MS)
		this.child.stdin.write(`${p.line}\n`)
	}

	private drain() {
		while (this.buf.length >= 5) {
			const len = this.buf.readInt32LE(1)
			if (this.buf.length < 5 + len) return
			// A copy: a view would pin the whole read buffer for as long as the frame is cached.
			const reply = { type: String.fromCharCode(this.buf[0]), body: Buffer.from(this.buf.subarray(5, 5 + len)) }
			this.buf = this.buf.subarray(5 + len)
			clearTimeout(this.replyTimer)
			const p = this.busy
			this.busy = undefined
			p?.done(reply)
			this.next()
		}
	}
}
