/**
 * The browser view's listener as this process runs it: starting and stopping it to match
 * the setting, moving its port, and taking up settings another surface changed on disk.
 */
import fs from 'node:fs'
import os from 'node:os'
import { clipboard } from '../kitty.ts'
import { selfGrantsLink } from '../notify.ts'
import * as awake from '../awake.ts'
import * as cfgStore from '../config.ts'
import { createServer } from '../serve.ts'
import type { GrantEvent } from '../serve/http.ts'
import { approveFromRoom, onGrantEnd, waitingRequests } from '../grants.ts'
import { HOSTS, type Share, bindAddress, shareOf } from '../sharing.ts'
import { isGuildhall, portHolder } from '../service.ts'
import { announce, withdraw } from '../servers.ts'
import { claimed } from '../serve/claim.ts'
import { AWAKE_PINNED, CODEX_PINNED, DEMO, HEADLESS, PORT_PINNED, QWEN_PINNED, cfg } from './run.ts'
import { OUT } from './screen.ts'
import { draw } from './draw.ts'
import { applyAwake } from './toggles.ts'
import { setPortNote } from './keys.ts'

export let server: import('node:http').Server | null = null
export let serveError = ''
/**
 * Whether the port is held by ANOTHER GUILDHALL, as a fact rather than as prose.
 *
 * The footer used to work this out by searching the error message for the words
 * "already served". That made a user-visible state depend on the wording of a
 * sentence, and the next commit to improve the wording — naming the holder and its
 * pid, which is strictly better text — silently flipped every handover from "the
 * browser view is up, served by the daemon" to "share failed". The view was working
 * the whole time.
 *
 * A boolean cannot be reworded.
 */
export let serveHandover = false
/**
 * What a remote device has typed into this machine, newest first.
 *
 * Shown in the footer while control is armed. A remote caller that can act here
 * must not be able to act invisibly, and the machine's own screen is the one
 * place the person who owns it is certain to be looking.
 */
export const remoteLog: { at: number; proj: string; text: string; ok: boolean; by?: string }[] = []

/**
 * Where grant news goes besides the screen: the phone (`alert`) and the service log (`log`).
 * Set by room.ts, which owns the notifier and knows whether it is the headless service; a
 * setter rather than an import because room.ts already imports this module.
 *
 * The log matters because the headless service is the NORMAL holder of the port, and it
 * draws no screen: without this a request, an approval and every send made with a grant
 * happened where nobody could see them.
 */
let report: { alert?: (title: string, message: string, click: string) => void; log?: (line: string) => void } = {}
export const setGrantReport = (r: typeof report) => (report = r)

/**
 * The notification's link names THIS computer, so a phone that knows several opens the
 * right one's requests — the same form the asking computer's own notification uses (see
 * grantsLink). Read at call time: the port can be changed while running.
 */
const selfLink = () => selfGrantsLink(os.hostname(), cfg.port)

const hhmm = (t: number) => new Date(t).toTimeString().slice(0, 5)

/** Whether THIS process serves the port, and so holds the grants the room would show. */
const serving = () => !!server?.listening

/**
 * The request still waiting, if any, as the remote line draws it. It holds that line for as
 * long as it waits rather than scrolling off under the next send: the owner has to see the
 * code to compare it, and approving is the one thing here that hands out control. Only in
 * the process that serves: another one's grants are not in this one's memory.
 */
export function waitingLine(now = Date.now()) {
	if (!serving()) return null
	const list = waitingRequests(now)
	const p = list[0]
	if (!p) return null
	const how = list.length > 1 ? `${list.length - 1} more asking — approve in the browser` : 'G approves 1 h'
	const text = `code ${p.code} · ${p.from} asks for control for ${p.minutes} min · ${how}${says(p)}`
	return { at: p.created, proj: '', text, ok: true, by: 'grant' }
}

/** The room's `G` — see approveFromRoom for when it refuses — logged like any approval. */
export function approveWaiting() {
	if (!serving()) return note('this room is not the one serving — approve in the browser')
	const r = approveFromRoom()
	if (r.ok) logGrant({ kind: 'approved', from: r.grant.from, label: r.grant.label, expires: r.grant.expires })
	else note('why' in r ? r.why : r.error)
}

function note(text: string) {
	remoteLog.unshift({ at: Date.now(), proj: '', text, ok: false, by: 'grant' })
	remoteLog.length = Math.min(remoteLog.length, 20)
}

function logGrant(e: GrantEvent) {
	remoteLog.unshift({ at: Date.now(), proj: '', text: grantLine(e), ok: e.kind !== 'denied', by: 'grant' })
	remoteLog.length = Math.min(remoteLog.length, 20)
	report.log?.(`grant: ${grantLine(e)}`)
}

// Grants that end on their own, or all at once, are news too.
onGrantEnd((g, why) => {
	const line = `${g.from} may no longer control: ${why}${says(g)}`
	remoteLog.unshift({ at: Date.now(), proj: '', text: line, ok: false, by: 'grant' })
	remoteLog.length = Math.min(remoteLog.length, 20)
	report.log?.(`grant: ${line}`)
})

/** The label is the asker's claim, so it always goes LAST, after the code and the address. */
const says = (g: { label: string }) => (g.label ? ` · says it is "${g.label}"` : '')

/** A grant event as one line of the remote log. The code leads, before anything the
 *  asking computer chose to call itself. */
function grantLine(e: GrantEvent): string {
	if (e.kind === 'asked') return `code ${e.code} · ${e.from} asks for control for ${e.minutes} min${says(e)}`
	if (e.kind === 'approved') return `${e.from} may control until ${hhmm(e.expires ?? 0)}${says(e)}`
	return `${e.from} ${e.kind}${says(e)}`
}

/**
 * A room gives way to the login service: lets go of the port when the service has claimed
 * it, and does not take it while the claim stands (serve/claim.ts). True when it gave way.
 */
function gaveWay(): boolean {
	if (HEADLESS || !claimed(cfg.port)) return false
	if (server) {
		const old = server
		server = null
		withdraw()
		old.close()
		// Its open streams too, or a browser stays connected to this older code.
		old.closeAllConnections()
	}
	serveHandover = true
	serveError = `port ${cfg.port} belongs to the login service`
	return true
}

/** Every poll: hand the port to the service, or take it up once nobody else will. */
export function settlePort() {
	if (!cfg.serve || gaveWay()) return
	if (!server && serveHandover) syncServe()
}

/** Start or stop the listener to match the setting. Returns what happened. */
export function syncServe() {
	if (cfg.serve === !!server) return
	if (!cfg.serve) {
		server?.close()
		server = null
		withdraw()
		return
	}
	if (gaveWay()) return
	try {
		server = createServer({
			port: cfg.port,
			host: cfg.host,
			// read at call time, like `control` below, so pressing x or flipping the
			// menu bar switch reaches the browser without a restart
			codex: () => cfg.codex,
			qwen: () => cfg.qwen,
			demo: DEMO,
			// read at call time, so toggling control in the running app takes effect
			// at once rather than at the next restart
			control: () => cfg.control,
			onSend: (proj, text, ok, by) => {
				// Every remote send is announced here. Somebody typing into this
				// machine from a phone must not be able to do it without it appearing
				// on the machine's own screen.
				remoteLog.unshift({ at: Date.now(), proj, text, ok, by })
				remoteLog.length = Math.min(remoteLog.length, 20)
				// What a grant does goes to the service log too: see setGrantReport.
				if (by) report.log?.(`${by} → ${proj}: ${text.replace(/\s+/g, ' ').slice(0, 120)}${ok ? '' : ' (failed)'}`)
				draw()
			},
			onGrant: (e) => {
				logGrant(e)
				// The code, and nothing secret: it is shown on this screen anyway, and it is
				// only good for matching against what the asking computer prints.
				if (e.kind === 'asked') report.alert?.('A computer asks to control this one', `code ${e.code} — ${e.from}${says(e)}`, selfLink())
				draw()
			},
		})
		server.on('error', (e: NodeJS.ErrnoException) => {
			// A busy port is the NORMAL case once the headless service exists: it holds
			// the port at login, so a room opened afterwards cannot have it and does not
			// need it. Saying only "in use" made the expected arrangement read as a
			// fault, and the fault it suggested — something is broken, sharing is down —
			// is the opposite of the truth, since the browser view is being served by
			// the thing that took the port.
			// Do not name a culprit that may not be the culprit. This said "the daemon has
			// it", and the thing holding the port is just as often an interactive room —
			// which is what made a real conflict read like a daemon problem.
			/**
			 * Name the holder, and say whether waiting will help.
			 *
			 * It said only "already served by another process", which under launchd becomes
			 * an identical line every ten seconds forever with nothing to act on. The two
			 * cases need different responses and the log could not tell them apart: another
			 * guildhall WILL let go, so retrying is right; anything else will not, so
			 * retrying is a loop that cannot end.
			 */
			if (e.code === 'EADDRINUSE') {
				const holder = portHolder(cfg.port)
				const mine = holder ? isGuildhall(holder.pid) : false
				// Nobody found is not "not guildhall": on a busy machine the lookup comes back empty,
				// or the holder let go in between. The starting service tries again either way
				// (room.ts gives it ten seconds); giving up cost it a minute.
				serveHandover = mine || (HEADLESS && !holder)
				serveError = holder
					? mine
						? `port ${cfg.port} is held by another guildhall (pid ${holder.pid}) — waiting for it to let go`
						: `port ${cfg.port} is held by ${holder.cmd} (pid ${holder.pid}), which is not guildhall — this will not clear on its own; change the port`
					: `port ${cfg.port} is already served by another process`
			} else serveError = e.code ?? 'failed'
			server = null
			// The INTENT to serve survives a handover. Clearing it meant the room gave up
			// permanently: the daemon holding the port at login is the normal arrangement,
			// and when it stops — or the port is changed from the menu bar — nothing was
			// left to notice. The poll retries while this is true; see `retryServe`.
			if (!serveHandover) cfg.serve = false
		})
		// Announced once the bind SUCCEEDS, not before: a failed listen must not leave a
		// file claiming this process is serving, or the next room would warn about a
		// server that never started.
		/**
		 * State is cleared when the bind SUCCEEDS, never before it is attempted.
		 *
		 * It used to be cleared synchronously after `.listen()`, which is asynchronous.
		 * With a once-a-poll retry behind it that produced a visible flash: for one frame
		 * `server` was non-null and the error was cleared, so the header read "◉ sharing",
		 * then the EADDRINUSE handler fired and it read "◉ :4208 by daemon" again. Twice a
		 * second, forever, on a machine where the daemon legitimately holds the port.
		 */
		server.on('listening', () => {
			serveError = ''
			serveHandover = false
			announce(cfg.port, cfg.host)
			draw()
		})
		server.listen(cfg.port, bindAddress(cfg.host))
	} catch {
		server = null
		cfg.serve = false
		serveError = 'failed to start'
	}
}

/**
 * Take up the settings another surface may have changed on disk.
 *
 * Every process here loaded `cfg` once at launch, so the menu bar's switches wrote
 * config.json and reached nothing that was already running: the headless service
 * kept serving what it started with, and a room went one worse — its next
 * `cfgStore.save(cfg)` wrote the stale value straight back over the change.
 *
 * Called before the save-capable code in each poll for that reason: disk wins, then
 * a keystroke here beats disk, which is the order that cannot lose an edit.
 *
 * Only the two fields built to be read live. `port` and `host` cannot move under a
 * bound listener, `serve` is the headless process's entire job, and `labels` is
 * already re-read every frame.
 */
export function adoptDiskSettings() {
	const disk = cfgStore.load()
	/**
	 * The port and host, which used to be excluded from here on the grounds that
	 * "port and host cannot change under a bound listener". True, and the wrong
	 * conclusion: they cannot change under one, so the listener has to be REPLACED —
	 * and doing nothing meant changing the port in the menu bar reached the service
	 * and never reached a room that was already open. The room went on reporting the
	 * old port, and on failing to bind it.
	 */
	/**
	 * Only when the file is actually there.
	 *
	 * `load()` cannot distinguish "no config" from "config unreadable" — it catches and
	 * returns the defaults either way. Both writers are atomic, so a torn read is not
	 * possible; a MISSING file is, and without this guard that would silently move a
	 * running room to the default port and rebind it, which is a strange thing to have
	 * happen because a file went away.
	 */
	const present = fs.existsSync(cfgStore.configPath())
	if (present && !PORT_PINNED && (disk.port !== cfg.port || disk.host !== cfg.host)) {
		cfg.port = disk.port
		cfg.host = disk.host
		if (server) {
			server.close()
			server = null
		}
		serveError = ''
		serveHandover = false
		syncServe()
	}
	// A one-run flag outranks the file for the whole run. Without this the first poll
	// two seconds in silently undid `--no-codex`, which is the flag somebody reaches
	// for precisely because something looks wrong.
	if (!CODEX_PINNED) cfg.codex = disk.codex
	if (!QWEN_PINNED) cfg.qwen = disk.qwen
	cfg.control = disk.control
	adoptNotify(disk, present)
	/**
	 * The awake settings, so the menu bar toggle reaches a room that is already open.
	 *
	 * `saveNow()` in the menu bar restarts the headless service only when it is SERVING,
	 * so without this a machine told never to sleep would keep sleeping until something
	 * restarted — the port lesson above, with a different setting. Applied through
	 * `configure` rather than by assignment because a live assertion has its flags baked
	 * into the running caffeinate and has to be dropped for them to change.
	 */
	if (present && !AWAKE_PINNED && (disk.awakeMode !== cfg.awakeMode || disk.awakeDisplay !== awake.holdsDisplay())) {
		cfg.awakeMode = disk.awakeMode
		cfg.awakeDisplay = disk.awakeDisplay
		applyAwake(disk.awakeMode)
	}
}

/**
 * So turning phone notifications on, off or elsewhere reaches a process already running.
 *
 * Its own function because the guard needs exactly this and nothing else from
 * `adoptDiskSettings`: the guard never serves, so taking up a port change there would bind
 * a listener in a process that has no business answering one. Only when the file is
 * there, for the reason given above.
 */
export function adoptNotify(disk = cfgStore.load(), present = fs.existsSync(cfgStore.configPath())) {
	if (present) cfg.notify = disk.notify
}

/**
 * Move the listener to `next`, and put it back if that fails.
 *
 * Without the restore, mistyping a port that something else already holds would
 * disable sharing outright: the EADDRINUSE handler in `syncServe` sets serve to
 * false, so the panel would go from "sharing on port 4318" to off, and the address
 * you were reading would be gone. Changing a setting must not be able to turn the
 * feature off.
 *
 * The old listener is closed first because binding the new port while the old one
 * is held is not what "change the port" means — one process, one address.
 */
/**
 * Put an address on the clipboard, and say so on the port line.
 *
 * OSC 52 has no reply, so there is nothing to check: some terminals refuse it
 * outright and none of them answer. The note therefore says what was sent rather
 * than that it arrived — claiming a copy that silently failed is worse than
 * saying nothing, because the address is then pasted from memory.
 */
export function copyAddress(url: string) {
	OUT.write(clipboard(url))
	setPortNote(`sent ${url} to the clipboard`)
}

const ORDER: Share[] = ['tailscale', 'network', 'local']

/**
 * Who can reach it, cycled from the room: your Tailscale devices, every network, this
 * computer. Takes effect at once and is saved, like the port. It was settable only by
 * editing config.json, which is what the PC needed and nothing on screen said (B-17).
 */
export function cycleReach() {
	const next = ORDER[(ORDER.indexOf(shareOf(cfg.host)) + 1) % ORDER.length]!
	cfg.host = HOSTS[next]
	cfgStore.save(cfg)
	if (server) {
		server.close()
		server = null
		syncServe()
	}
	draw()
}

export function movePort(next: number) {
	const was = cfg.port
	server?.close()
	server = null
	cfg.port = next
	cfg.serve = true
	syncServe()
	// `listen` is asynchronous, so a bind failure lands on the error handler rather
	// than here. Give it a tick, then judge by whether a listener actually exists.
	setTimeout(() => {
		if (server) {
			cfgStore.save(cfg)
			setPortNote(`moved to ${next} — the old address stops working`)
		} else {
			cfg.port = was
			cfg.serve = true
			serveError = ''
			syncServe()
			setPortNote(`${next} is in use — kept ${was}`)
		}
		draw()
	}, 150)
}
