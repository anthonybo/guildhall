/**
 * Finding and running the herdr CLI.
 *
 * Always the CLI, never herdr's socket: on the Mac and Linux the server listens on
 * `~/.config/herdr/herdr.sock`, on Windows on a named pipe, and the CLI knows which. Talking
 * to the socket directly would make the transport guildhall's problem on every platform.
 *
 * Measured on herdr 0.9.5: every command except `pane read` prints `{"id":…,"result":{…}}`;
 * `pane read` prints the screen as raw text. A failure exits 1 with
 * `{"error":{"code":…,"message":…}}` (a usage error exits 2), and with no server running the
 * CLI answers `server_not_running` in ~14ms rather than starting one.
 */
import { execFile } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

export type Out = { ok: true; out: string } | { ok: false; error: string; code?: string; missing?: boolean }

/** Runs one herdr command. Injected, so the host can be tested without herdr installed. */
export type Runner = (args: string[]) => Promise<Out>

const runnable = (file: string) => {
	try {
		const st = fs.statSync(file)
		if (!st.isFile()) return false
		if (process.platform !== 'win32') fs.accessSync(file, fs.constants.X_OK)
		return true
	} catch {
		return false
	}
}

/**
 * Where herdr is: `GUILDHALL_HERDR`, else on PATH, else where its installer puts it.
 *
 * The fallback matters because the installed service (launchd, systemd) starts with a bare
 * PATH that does not include `~/.local/bin` — the same reason `cmuxreach.ts` exists.
 *
 * Windows is UNVERIFIED on a real machine. herdr's own installer (herdr.dev/install.ps1,
 * read 2026-12-13) puts `herdr.exe` in `~\.herdr\packages\standalone\current` (`HERDR_HOME`
 * moves `~\.herdr`), keeps `%LOCALAPPDATA%\Programs\Herdr\bin` as a junction to it, and
 * puts the release directory on the user PATH. `herdr-core.exe`/`hc.exe` belong to the
 * separate Herdr app, which does not share agents with this one, so they are not tried.
 */
export function findHerdr(
	env: NodeJS.ProcessEnv = process.env,
	platform: NodeJS.Platform = process.platform,
	exists: (file: string) => boolean = runnable,
	home = os.homedir(),
): string | null {
	if (env.GUILDHALL_HERDR) return env.GUILDHALL_HERDR
	const win = platform === 'win32'
	const p = win ? path.win32 : path.posix
	const name = win ? 'herdr.exe' : 'herdr'
	const dirs = (env.PATH ?? env.Path ?? '').split(win ? ';' : ':').filter(Boolean)
	for (const dir of dirs) if (exists(p.join(dir, name))) return p.join(dir, name)
	const fallbacks = win
		? [
				p.join(env.HERDR_HOME || p.join(home, '.herdr'), 'packages', 'standalone', 'current', name),
				...(env.LOCALAPPDATA ? [p.join(env.LOCALAPPDATA, 'Programs', 'Herdr', 'bin', name)] : []),
			]
		: [p.join(home, '.local', 'bin', name)]
	return fallbacks.find(exists) ?? null
}

/** herdr's own words for a failure, from its JSON error if it printed one. */
export function failure(stdout: string, stderr: string, fallback: string): { error: string; code?: string } {
	for (const s of [stderr, stdout]) {
		try {
			const e = JSON.parse(s.trim())?.error
			if (e?.message) return { error: String(e.message).slice(0, 300), ...(e.code ? { code: String(e.code) } : {}) }
		} catch {
			// not JSON: fall through to the raw text
		}
	}
	return { error: (stderr || stdout || fallback).trim().slice(0, 300) || 'herdr failed' }
}

/**
 * The real runner. Ten seconds is generous: every call measured here answered in 21-29ms
 * wall time (20 runs each of `api snapshot`, `pane list`, `pane process-info`, `pane read`).
 */
export function cliRunner(bin: string, timeout = 10_000): Runner {
	// A `.js`/`.mjs` GUILDHALL_HERDR is run by this node. That is for stand-ins: a test's fake
	// herdr used to be a sh script, which Windows cannot execute, and herdr is the Windows
	// host — so the one end-to-end spawn test could not run on the platform it matters most
	// on. A node script runs on both, through execFile, with no shell.
	const [file, pre] = /\.[cm]?js$/i.test(bin) ? [process.execPath, [bin]] : [bin, []]
	return (args) =>
		new Promise((resolve) => {
			// execFile THROWS, synchronously, for an argument holding a NUL — inside a promise
			// executor that becomes a rejection nobody catches, and it took the whole server
			// down once on the codex path (see askCodex in control.ts). Refused here instead.
			if (args.some((a) => a.includes('\0'))) return resolve({ ok: false, error: 'no NUL characters' })
			try {
				execFile(file, [...pre, ...args], { timeout, maxBuffer: 8 << 20, windowsHide: true, encoding: 'utf8' }, (err, stdout, stderr) => {
					if (!err) return resolve({ ok: true, out: stdout })
					const code = (err as NodeJS.ErrnoException).code
					if (code === 'ENOENT' || code === 'EACCES') return resolve({ ok: false, error: 'herdr is not installed', missing: true })
					resolve({ ok: false, ...failure(stdout, stderr, err.message) })
				})
			} catch (e) {
				resolve({ ok: false, error: String((e as Error)?.message ?? e).slice(0, 200) })
			}
		})
}

/** The `result` of a JSON reply, or the failure. */
export function result<T>(o: Out): { ok: true; result: T } | { ok: false; error: string; code?: string; missing?: boolean } {
	if (!o.ok) return o
	try {
		const parsed = JSON.parse(o.out)
		if (parsed?.error) return { ok: false, ...failure(o.out, '', 'herdr failed') }
		if (parsed && typeof parsed === 'object' && 'result' in parsed) return { ok: true, result: parsed.result as T }
	} catch {
		// fall through
	}
	return { ok: false, error: 'herdr gave a reply this could not read' }
}
