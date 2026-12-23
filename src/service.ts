import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { dropClaim } from './serve/claim.ts'
import { DEFAULT_PORT } from './port.ts'
import { commandOf, portListener } from './platform/processes.ts'
import { sleepSync } from './platform/run.ts'
import { launchd } from './platform/service-darwin.ts'
import type { ServiceBackend, ServiceResult } from './platform/service-types.ts'
import { windowsService } from './platform/service-win32.ts'

/**
 * Install or remove the login service that serves the browser view.
 *
 * One implementation, because there are three callers and a plist is exactly the
 * kind of thing that grows a second copy: the installer's `--serve`, the menu bar
 * panel's toggle, and `guildhall --set-serve` typed by hand. The menu bar version
 * was originally going to be Swift writing its own plist, which would have been a
 * fourth idea of what the service looks like in a codebase that had just been
 * cleaned of four different ideas of what the settings are.
 *
 * The panel showing "go run a script in the terminal" was the thing this replaces.
 * A control panel does not get to answer that way — the same objection the control
 * password already records, for the same reason.
 *
 * The mechanism is per platform — launchd on macOS, a Startup-folder launcher on Windows
 * (platform/service-*.ts) — and everything that decides whether it WORKED is here, shared,
 * because that is the part that went wrong three times (MISTAKES.md: "Reporting that a
 * service started"). Linux has no mechanism yet: a systemd user unit is the natural one,
 * and is left for someone who can test it rather than shipped untried.
 */

export type { ServiceResult }

const root = () => path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')

/** This platform's mechanism, or null where there is none. */
function backend(): ServiceBackend | null {
	if (process.platform === 'darwin') return launchd
	if (process.platform === 'win32') return windowsService()
	return null
}

const unsupported = (): ServiceResult => ({
	ok: false,
	why: `no login service on ${process.platform} yet — run \`guildhall --headless\` from your own startup mechanism`,
})

/** The port the service will use, from the one place that owns it. */
function port(): number {
	try {
		const raw = JSON.parse(fs.readFileSync(path.join(os.homedir(), '.config', 'guildhall', 'config.json'), 'utf8'))
		return Number.isInteger(raw.port) ? raw.port : DEFAULT_PORT
	} catch {
		return DEFAULT_PORT
	}
}

/** Is this pid another guildhall? Then the port is not a conflict, it is a handover. */
export function isGuildhall(pid: string): boolean {
	return /main\.mjs|guildhall/.test(commandOf(pid))
}

/**
 * Who is listening on a port, if anyone.
 *
 * Because the failure this exists to catch is invisible otherwise: the service
 * starts, cannot bind, exits 1, and launchd retries it forever — while the thing
 * that asked for it reported success. That is what "I turned it on and the browser
 * shows nothing" is, every time.
 *
 * A port probe alone cannot tell them apart: an interactive room answering on the
 * same port looks exactly like a working service. So the holder is identified by
 * pid, not by whether something replies.
 */
export const portHolder = (p: number): { pid: string; cmd: string } | null => portListener(p)

/** Is the job loaded right now? The only honest answer to "is it serving". */
export function serviceLoaded(): boolean {
	return backend()?.loaded() ?? false
}

export function serviceInstalled(): boolean {
	const b = backend()
	return b ? fs.existsSync(b.file()) : false
}

/** Turn the browser-view service on: install the agent if needed, then load it. */
export function serviceOn(): ServiceResult {
	const b = backend()
	if (!b) return unsupported()
	// A port held by ANOTHER GUILDHALL is not a conflict and must not be reported as
	// one. The room already treats this arrangement as normal in the other order —
	// "a room opened after the service cannot have the port and does not need it" —
	// and the same is true reversed: the browser view is being served, by the room.
	//
	// The first version refused here and told the person to quit their own room. That
	// is not an answer; it is handing the user a collision between two halves of one
	// program. The agent is installed either way, and launchd's retry is what makes it
	// take over the moment the room lets go.
	const before = portHolder(port())
	// Not our own service being restarted: that was called "a guildhall room" (B-32).
	const handover = before !== null && before.pid !== b.pid() && isGuildhall(before.pid)
	if (before && !handover && !b.loaded()) {
		return {
			ok: false,
			why: `port ${port()} is held by ${before.cmd} (pid ${before.pid}), which is not guildhall. Choose another port.`,
		}
	}
	const written = b.install(root())
	if (!written.ok) return written
	const started = b.start()
	if (!started.ok) return started
	// Wait until OUR job is the thing listening, and say so only then.
	//
	// Three weaker versions of this check were wrong in a way that mattered. Returning
	// as soon as bootstrap succeeded reported success over a process that had not
	// started. Checking that something answers the port cannot tell our service from
	// an interactive room on the same port — which is how a real conflict looked like
	// a working service. Checking only the exit code misses the case where the job is
	// alive but has not bound yet: measured, node takes over two seconds from launch
	// to listening, so a two-second check reported failure over a service that was
	// about to work perfectly.
	//
	// The port holder's pid MATCHING the job's pid is the one unambiguous answer, and
	// it is the last step of the chain — what a browser would actually reach.
	const deadline = Date.now() + b.waitMs
	for (let i = 0; i < 40 && Date.now() < deadline; i++) {
		const code = b.lastExit()
		if (!handover && code !== null && code !== 0) {
			const tail = logTail(b)
			return { ok: false, why: `it starts and immediately exits (code ${code})${tail ? `: ${tail}` : ''}` }
		}
		const holder = portHolder(port())
		if (holder && holder.pid === b.pid()) return { ok: true, note: 'serving' }
		sleepSync(250)
	}
	if (handover && portHolder(port())?.pid === before.pid) {
		// A room lets go within seconds (serve/claim.ts), but one opened before it learned to
		// does not. Not a failure: the browser view is reachable, served by that room.
		return {
			ok: true,
			note: `installed, but a guildhall room (pid ${before.pid}) from an older version still has port ${port()}, so the browser view runs its old code. Close that room and the service takes over within a minute.`,
		}
	}
	const tail = logTail(b)
	// Forty quarter-second polls is the ten seconds; a bounded backend says its own bound.
	const waited = Number.isFinite(b.waitMs) ? `${b.waitMs / 1000} seconds` : 'ten seconds'
	return { ok: false, why: `it loaded but is not listening on port ${port()} after ${waited}${tail ? `: ${tail}` : ''}` }
}

/** The last line of the service's own log, which usually says exactly what failed. */
function logTail(b: ServiceBackend): string {
	try {
		const lines = fs.readFileSync(b.logFile(), 'utf8').trim().split(/\r?\n/)
		return lines[lines.length - 1]?.replace(/^\S+ \S+\s+/, '') ?? ''
	} catch {
		return ''
	}
}

/**
 * Turn it off: unload AND remove the agent.
 *
 * Removing it is the point. `bootout` alone stops it until the next login, and
 * `RunAtLoad` then brings back a service the person switched off — which is the
 * same shape of surprise as the default that made this setting necessary.
 */
export function serviceOff(): ServiceResult {
	const b = backend()
	if (!b) return unsupported()
	if (!b.stop()) return { ok: false, why: `could not see what ${b.what} is running, so nothing was stopped; try again` }
	try {
		if (fs.existsSync(b.file())) fs.unlinkSync(b.file())
	} catch (e) {
		return { ok: false, why: `stopped it, but could not remove ${b.file()}: ${(e as Error).message}` }
	}
	if (b.loaded()) return { ok: false, why: `${b.what} still reports the job as loaded` }
	// Off for good, so an open room may serve at once rather than wait for it to come back.
	dropClaim(port())
	return { ok: true, note: 'stopped' }
}
