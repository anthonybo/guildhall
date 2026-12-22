/**
 * System usage (B-37): how busy this computer's processors are, how much memory is in
 * use and how full its disks are, for the browser's usage window.
 *
 * Read only when somebody asks. There is no timer here: a page with the window open
 * asks every couple of seconds, and when nobody asks nothing runs. Processor load is
 * the share of time not idle BETWEEN two reads of the counters, so it needs a previous
 * read; the first ask (or one after a long silence) takes two reads a moment apart
 * rather than answering with nothing or with an average over the silence.
 *
 * Measured on the Mac (ps cputime of the server across 30 asks, one a second): 90 ms,
 * so 3 cpu-ms a reading, the HTTP and password check included. At one ask every 2 s
 * that is 0.15% of one core, and only while a usage window is open.
 *
 * All from node itself (os, fs.statfs), so it works on every platform with no helper
 * process. The one exception is memory on a Mac, where os.freemem() counts only pages
 * nobody has touched and reads nearly all memory as in use on an idle machine; `vm_stat` is asked instead.
 */
import { execFile } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'

export type CpuTimes = { idle: number; total: number }
export type Disk = { name: string; used: number; total: number }
export type Reading = {
	/** Percent of all processors busy, 0-100. */
	cpu: number
	/** The same per logical processor. */
	cores: number[]
	mem: { used: number; total: number }
	disks: Disk[]
	/** The 1-minute load average; null on Windows, which has none. */
	load: number | null
	/** Seconds since the computer started. */
	uptime: number
	model: string
}

/** Several pages open at once share one reading this recent, rather than each taking its own. */
export const MIN_GAP_MS = 1_000
/** A previous read older than this would average over a silence, not show now. */
export const STALE_MS = 10_000
/** How far apart the two reads of a cold start are. Short enough to feel instant,
 *  long enough that the counters (which tick in 10-16 ms steps) have moved. */
export const WARM_MS = 250
/** Which drives exist is looked up this often; how full they are, on every reading. */
const DRIVES_EVERY_MS = 60_000

export const snapshot = (): CpuTimes[] =>
	os.cpus().map(({ times: t }) => ({ idle: t.idle, total: t.user + t.nice + t.sys + t.idle + t.irq }))

/** Percent busy between two snapshots, overall and per processor. A processor whose
 *  counters did not move (or that appeared in between) reads 0, not NaN. */
export function busy(a: CpuTimes[], b: CpuTimes[]): { cpu: number; cores: number[] } {
	let idle = 0
	let total = 0
	const cores = b.map((now, i) => {
		const was = a[i]
		const dt = was ? now.total - was.total : 0
		if (dt <= 0) return 0
		const di = Math.min(dt, Math.max(0, now.idle - was!.idle))
		idle += di
		total += dt
		return round1(100 * (1 - di / dt))
	})
	return { cpu: total > 0 ? round1(100 * (1 - idle / total)) : 0, cores }
}

const round1 = (n: number) => Math.round(n * 10) / 10

/** Bytes in use from `vm_stat`: active + wired + compressed, which is what Activity
 *  Monitor's "Memory Used" comes to within a few percent. Inactive and speculative
 *  pages are left out: the system hands them over the moment anything asks. */
export function usedFromVmStat(text: string): number | undefined {
	const page = Number(/page size of (\d+) bytes/.exec(text)?.[1])
	const pages = (label: string) => Number(new RegExp(`${label}:\\s+(\\d+)`).exec(text)?.[1])
	const used = pages('Pages active') + pages('Pages wired down') + pages('Pages occupied by compressor')
	return Number.isFinite(page * used) ? page * used : undefined
}

async function memory(): Promise<Reading['mem']> {
	const total = os.totalmem()
	if (process.platform === 'darwin') {
		const out = await new Promise<string>((done) => execFile('/usr/bin/vm_stat', { timeout: 2_000 }, (_e, stdout) => done(stdout ?? '')))
		const used = usedFromVmStat(out)
		if (used !== undefined) return { used: Math.min(used, total), total }
	}
	return { used: total - os.freemem(), total }
}

let drives: { at: number; paths: [name: string, path: string][] } | undefined

/** A drive that does not answer (a network drive that is away) must not hold the
 *  reading up, so each is given a moment and then left out. */
const statfs = (path: string) =>
	new Promise<fs.StatsFs | undefined>((done) => {
		const giveUp = setTimeout(() => done(undefined), 500)
		fs.promises
			.statfs(path)
			.then(done, () => done(undefined))
			.finally(() => clearTimeout(giveUp))
	})

async function disks(): Promise<Disk[]> {
	if (!drives || Date.now() - drives.at > DRIVES_EVERY_MS) {
		let paths: [string, string][]
		if (process.platform === 'win32') {
			const letters = [...'CDEFGHIJKLMNOPQRSTUVWXYZ']
			const there = await Promise.all(letters.map((l) => statfs(`${l}:\\`)))
			paths = letters.filter((_, i) => (there[i]?.blocks ?? 0) > 0).map((l) => [`${l}:`, `${l}:\\`])
		} else {
			// On a Mac `/` is the sealed system volume; the data volume is the one that fills.
			paths = [['/', process.platform === 'darwin' ? '/System/Volumes/Data' : '/']]
		}
		drives = { at: Date.now(), paths }
	}
	const out: Disk[] = []
	for (const [name, path] of drives.paths) {
		const s = await statfs(path)
		if (!s || !s.blocks) continue
		const total = s.blocks * s.bsize
		out.push({ name, total, used: total - s.bavail * s.bsize })
	}
	return out
}

type Deps = {
	snapshot: () => CpuTimes[]
	rest: () => Promise<Pick<Reading, 'mem' | 'disks'>>
	now: () => number
	sleep: (ms: number) => Promise<void>
}

const real: Deps = {
	snapshot,
	rest: async () => {
		const [mem, d] = await Promise.all([memory(), disks()])
		return { mem, disks: d }
	},
	now: Date.now,
	sleep: (ms) => new Promise((done) => setTimeout(done, ms)),
}

export class Usage {
	private last: { at: number; cpus: CpuTimes[] } | undefined
	private reading: { at: number; value: Reading } | undefined
	private pending: Promise<Reading> | undefined

	constructor(private deps: Deps = real) {}

	/** The current reading: a shared recent one, or a new one. */
	read(): Promise<Reading> {
		if (this.reading && this.deps.now() - this.reading.at < MIN_GAP_MS) return Promise.resolve(this.reading.value)
		this.pending ??= this.take().finally(() => (this.pending = undefined))
		return this.pending
	}

	private async take(): Promise<Reading> {
		const d = this.deps
		if (!this.last || d.now() - this.last.at > STALE_MS) {
			this.last = { at: d.now(), cpus: d.snapshot() }
			await d.sleep(WARM_MS)
		}
		const cpus = d.snapshot()
		const load = busy(this.last.cpus, cpus)
		this.last = { at: d.now(), cpus }
		const value: Reading = {
			...load,
			...(await d.rest()),
			load: process.platform === 'win32' ? null : round1(os.loadavg()[0] ?? 0),
			uptime: Math.round(os.uptime()),
			model: os.cpus()[0]?.model.trim() ?? '',
		}
		this.reading = { at: d.now(), value }
		return value
	}
}
