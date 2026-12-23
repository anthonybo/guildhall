/**
 * The headless service's claim on its port, so an open room hands it over (B-30).
 *
 * Why: a room keeps trying for the port while something else serves it, so in the second
 * the login service was down for an update the room took it, and kept it. The new service
 * found the port in use and exited, every minute, while the room served code from the day
 * it was opened (the PC, 2026-12-22). "The service wins when the room stops" was the rule,
 * and nobody knows to stop a room.
 *
 * The service writes `claims/<port>.json` before it first tries to listen and again while
 * it runs. A room that sees a fresh claim lets go, and does not take the port. Freshness
 * alone decides, never whether the pid is alive: a pid the system reused would keep the
 * port for nobody, forever.
 */
import fs from 'node:fs'
import path from 'node:path'
import { configPath } from '../config.ts'

/** How often a running service renews its claim. */
export const BEAT_MS = 30_000
/**
 * How long a claim outlives its last renewal. Longer than the 60 s the Windows launcher
 * sleeps between runs (service-win32.ts), or a room would take the port in that gap; and
 * so also how long a room waits before serving once the service is really gone.
 */
export const HOLD_MS = 90_000

const fileOf = (port: number) => path.join(path.dirname(configPath()), 'claims', `${port}.json`)

/** Say the service has this port, or is about to. */
export function claimPort(port: number, now = Date.now(), pid = process.pid) {
	try {
		const file = fileOf(port)
		fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 })
		// Renamed into place: a room reading half a file would see no claim and take the port.
		const tmp = `${file}.${pid}`
		fs.writeFileSync(tmp, JSON.stringify({ pid, at: now }), { mode: 0o600 })
		fs.renameSync(tmp, file)
	} catch {
		// Unclaimed is how it always was: the service still serves when the port is free.
	}
}

/** Drop the claim: the service was switched off, so a room may serve at once. */
export function dropClaim(port: number) {
	try {
		fs.rmSync(fileOf(port), { force: true })
	} catch {}
}

/** Whether a service other than this process has claimed the port. */
export function claimed(port: number, now = Date.now(), pid = process.pid): boolean {
	try {
		const c = JSON.parse(fs.readFileSync(fileOf(port), 'utf8')) as { pid?: unknown; at?: unknown }
		// Abs: a clock set back must not leave a claim from the future standing for hours.
		return c.pid !== pid && typeof c.at === 'number' && Math.abs(now - c.at) < HOLD_MS
	} catch {
		return false
	}
}
