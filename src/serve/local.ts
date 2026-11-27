/**
 * The room, answered over a private socket to whoever on this machine asks — which is the
 * menu bar app.
 *
 * The menu bar used to read the room by running `guildhall --sessions`, a fresh node
 * process, every 5 seconds idle and every 2 with its panel open. With the transcript
 * ledgers kept on disk a run is cheap for what it does, but starting node is not: measured
 * at ~0.38 cpu-s a run, which is 7-8% of a core around the clock on a machine where
 * nothing is happening. A guildhall that is already running has `collect()` warm at a few
 * cpu-ms, so asking it costs about a hundredth of that.
 *
 * WHY A UNIX SOCKET AND NOT THE HTTP SERVER. The bar moved off HTTP on purpose: serving the
 * browser view is a setting that is off by default, and the bar must not depend on a
 * listener that answers on every interface. A socket file in the config directory, mode
 * 0600, is reachable only by this user on this machine — the same reach as running
 * `guildhall --sessions` — and needs no passcode for the same reason.
 *
 * THE PROTOCOL IS NOTHING. Connect, and the snapshot is written and the socket closed.
 * There is no request to parse, so there is nothing for a caller to get wrong or abuse.
 *
 * ONE ANSWERER AT A TIME. The room in a terminal and the headless service run side by side,
 * and either may start first or stop first. Whoever binds the socket answers; the other
 * checks back every `RETRY` and takes over once the socket is gone or dead (a crash leaves
 * the file behind, and a connect to it is refused). The bar falls back to `--sessions`
 * whenever nobody answers, so a gap costs one slow poll, not a blank icon.
 */
import fs from 'node:fs'
import net from 'node:net'
import path from 'node:path'
import { configPath } from '../config.ts'

/** Resolved per call, beside config.json, so tests redirect it with GUILDHALL_CONFIG_DIR. */
export const socketPath = () => path.join(path.dirname(configPath()), 'room.sock')

/** How often a guildhall that is not answering checks whether it should be. A stat and,
 *  at most, one connect — nothing worth measuring. */
const RETRY = 30_000

let server: net.Server | null = null
let retry: NodeJS.Timeout | null = null
/**
 * The inode of the socket file this process bound. Holding a server does not prove the file
 * at the path is ours: two processes clearing the same dead socket can each unlink and
 * bind, and the first is left listening on a file that no longer exists. Comparing inodes
 * is how each tells whether the path is still its own.
 */
let ino = 0

const ours = (file: string) => {
	try {
		return ino !== 0 && fs.statSync(file).ino === ino
	} catch {
		return false
	}
}

/** Whether something is answering at `file` right now. */
function answering(file: string): Promise<boolean> {
	return new Promise((done) => {
		const c = net.connect(file)
		c.once('connect', () => (c.destroy(), done(true)))
		c.once('error', () => done(false))
	})
}

/**
 * Bind, if nobody else is answering. Resolves to whether this process now answers.
 *
 * BOUND AT A PRIVATE PATH, THEN RENAMED INTO PLACE. Node removes whatever file is at a
 * socket's path when the server closes — measured: a file put there by someone else was
 * gone after `close()`. Bound at `file` directly, a process letting go would delete the
 * socket of the one that replaced it. Bound at its own path, closing removes only that
 * (already renamed away), and replacing a dead socket is one atomic rename rather than an
 * unlink and a bind that two processes can interleave.
 */
async function claim(payload: () => string, file: string): Promise<boolean> {
	if (server) return true
	if (fs.existsSync(file) && (await answering(file))) return false
	// In the same directory, so the rename stays on one filesystem, and SHORTER than
	// `room.sock`: a unix socket path is capped at 104 bytes, and `room.sock.<pid>` made a
	// config directory that fit the real name fail to bind at all — measured at 99-103.
	const own = path.join(path.dirname(file), `.${process.pid}`)
	try {
		fs.unlinkSync(own)
	} catch {}
	const s = net.createServer((c) => {
		// A snapshot that throws must not take the process down with it; the bar reads an
		// empty answer as "nobody answered" and falls back.
		let body = ''
		try {
			body = payload()
		} catch {}
		c.on('error', () => {})
		c.end(body)
	})
	const ok = await new Promise<boolean>((done) => {
		s.once('error', () => done(false))
		s.listen(own, () => done(true))
	})
	if (!ok) return false
	// For the life of the server, not once: a second unhandled 'error' (an accept that
	// hits the fd limit) would take down the whole process, headless service included.
	// Letting go is enough — the retry claims again or defers.
	s.on('error', () => {
		if (server === s) abandon()
	})
	try {
		// Narrowed before it is reachable at the real path, so it is never open wider.
		fs.chmodSync(own, 0o600)
		ino = fs.statSync(own).ino
		fs.renameSync(own, file)
	} catch {
		s.close()
		ino = 0
		return false
	}
	server = s
	return true
}

/** The path `answerLocally` was asked to answer at, so `answeringLocally` can check it. */
let bound = ''

/**
 * Whether THIS process is the one answering right now — the single guildhall on the machine
 * that the menu bar is talking to. notify.ts uses it to elect one notifier.
 *
 * The inode, not just `server`: a process that lost a rename race still holds a listening
 * server until its next retry notices, up to `RETRY` later, and during that window two
 * processes would each believe they answer. Only one of them can own the file.
 */
export const answeringLocally = () => server !== null && bound !== '' && ours(bound)

/** Stop listening on a socket whose path now belongs to someone else (or no one). */
function abandon() {
	server?.close()
	server = null
	ino = 0
}

/**
 * Answer on the socket for as long as this process runs, or take over when the one that
 * does stops. Safe to call more than once.
 */
export function answerLocally(payload: () => string, file = socketPath(), every = RETRY) {
	if (retry) return
	bound = file
	// One claim at a time: two racing would each see the path free, and the loser's
	// stale-socket cleanup would delete the winner's.
	let claiming = false
	const attempt = () => {
		if (claiming) return
		claiming = true
		claim(payload, file)
			.catch(() => {})
			.finally(() => (claiming = false))
	}
	attempt()
	retry = setInterval(() => {
		// Listening on a file that was replaced or deleted reaches nobody; let go, and
		// the claim below either defers to whoever has it now or takes the path back.
		if (server && !ours(file)) abandon()
		if (!server) attempt()
	}, every)
	retry.unref()
	// Synchronous, because 'exit' handlers cannot wait: remove the file only if it is
	// ours, or a second guildhall would delete the first one's socket on its way out.
	process.on('exit', () => {
		if (ours(file)) try { fs.unlinkSync(file) } catch {}
	})
}

/** For tests: stop answering and forget, without exiting. */
export async function stopAnswering(file = socketPath()) {
	if (retry) clearInterval(retry)
	retry = null
	const s = server
	const mine = ours(file)
	server = null
	ino = 0
	if (!s) return
	await new Promise<void>((done) => s.close(() => done()))
	if (mine) try { fs.unlinkSync(file) } catch {}
}
