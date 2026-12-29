/**
 * The parts of the desktop film that need no browser: taking the bytes apart, and when to
 * show a picture (film.ts plays it, src/desktop/film.ts sends it).
 */

export type Packet = { kind: number; at: number; body: Uint8Array<ArrayBuffer> }

const HEAD = 13

/** Puts packets together from chunks that end anywhere. */
export class Unpacker {
	private have = new Uint8Array(1 << 18)
	private n = 0

	push(chunk: Uint8Array): Packet[] {
		if (this.n + chunk.length > this.have.length) {
			const more = new Uint8Array((this.n + chunk.length) * 2)
			more.set(this.have.subarray(0, this.n))
			this.have = more
		}
		this.have.set(chunk, this.n)
		this.n += chunk.length
		const out: Packet[] = []
		let from = 0
		while (this.n - from >= HEAD) {
			const head = new DataView(this.have.buffer, from, HEAD)
			const long = head.getUint32(0)
			if (this.n - from < HEAD + long) break
			out.push({ kind: head.getUint8(12), at: head.getFloat64(4), body: this.have.slice(from + HEAD, from + HEAD + long) })
			from += HEAD + long
		}
		this.have.copyWithin(0, from, this.n)
		this.n -= from
		return out
	}
}

const LEAST_MS = 40
const MOST_MS = 260
/** Behind by this much, the line is not carrying what it is sent. */
const LATE_MS = 700
/** One late picture is weather; this many in a row is the line. */
const LATE_PICTURES = 15

/**
 * Pictures are shown at the pace they were taken, a moment later. The network brings them
 * in bunches, and showing each as it lands is what a stutter is; the moment (`slack`)
 * evens that out, and is only as long as the line needs.
 *
 * The two clocks are never compared: `offset` is the smallest difference seen between
 * them, which is the quickest way here, and everything is measured against that.
 */
export class FilmClock {
	private offset = Infinity
	private late = 0

	/** `slack`: what the line needed so far, when a film goes on in a new answer. */
	constructor(public slack = 90) {}

	/** A picture taken at `at` (the PC's clock) landed at `now` (this one's). */
	came(at: number, now: number) {
		const took = now - at
		this.offset = Math.min(this.offset, took)
		const behind = took - this.offset
		this.late = behind > LATE_MS ? this.late + 1 : 0
		// Longer at once, shorter again slowly.
		this.slack = Math.min(MOST_MS, Math.max(LEAST_MS, behind + 25 > this.slack ? behind + 25 : this.slack - 0.15))
	}

	/** Pictures taken up to here are due. */
	due = (now: number) => now - this.offset - this.slack

	get overloaded() {
		return this.late >= LATE_PICTURES
	}
}
