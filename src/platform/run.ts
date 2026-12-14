/**
 * How the platform layer runs other programs, as one seam a test can replace.
 *
 * Every OS-specific question guildhall asks — who is this pid, who holds this port,
 * is the service loaded — is answered by running some other program and reading what it
 * prints. Routing all of them through `Run` is what lets the Windows answers be tested on
 * a Mac: a test hands in a runner that returns realistic `tasklist` or `netstat` output,
 * and the parser is exercised exactly as it would be on Windows.
 */
import { execFile, execFileSync } from 'node:child_process'

export type RunOpts = { timeout?: number; maxBuffer?: number }

/** Synchronous, throws on a non-zero exit exactly as `execFileSync` does — callers that
 *  read `stdout` off the error (lsof exits 1 when it finds nothing) keep working. */
export type Run = (cmd: string, args: string[], opts?: RunOpts) => string

/** The asynchronous twin, for the Windows process snapshot that must not block a poll. */
export type RunAsync = (cmd: string, args: string[], opts: RunOpts, done: (err: Error | null, out: string) => void) => void

/**
 * stderr is dropped, not inherited: every caller treats a failure as "no answer", and a
 * `ps: no such process` written into the terminal the room is drawing over is noise.
 * `windowsHide` matters only on Windows, where without it every call flashes a console.
 */
export const run: Run = (cmd, args, opts = {}) =>
	execFileSync(cmd, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], windowsHide: true, ...opts })

export const runAsync: RunAsync = (cmd, args, opts, done) => {
	const child = execFile(cmd, args, { encoding: 'utf8', windowsHide: true, ...opts }, (err, stdout) => done(err, String(stdout ?? '')))
	// never hold the process open for an answer nobody may still want
	child.unref?.()
}

type Done = (err: Error | null, stdout: string) => void

/**
 * Run a package-runner like `npx` or `bunx`, which on Windows is a `.cmd` shim.
 *
 * `execFile('npx')` cannot start a `.cmd` there — libuv only tries `.exe` and `.com` — and
 * since Node's fix for CVE-2024-27980 a `.cmd` refuses to run at all without a shell. So on
 * Windows this goes through the shell, and because the shell would then interpret the
 * arguments, it refuses any argument that is not a plain word: every caller passes fixed
 * flags and a date, and nothing a person typed ever reaches here.
 */
export function execTool(cmd: string, args: string[], opts: RunOpts, done: Done, platform: NodeJS.Platform = process.platform): void {
	if (platform !== 'win32') {
		execFile(cmd, args, { encoding: 'utf8', ...opts }, (err, stdout) => done(err, String(stdout ?? '')))
		return
	}
	if (![cmd, ...args].every((a) => /^[\w.-]+$/.test(a))) {
		done(new Error(`refusing to pass ${JSON.stringify(args)} through cmd.exe`), '')
		return
	}
	execFile(cmd, args, { encoding: 'utf8', windowsHide: true, shell: true, ...opts }, (err, stdout) => done(err, String(stdout ?? '')))
}

/**
 * Block for `ms` without a subprocess.
 *
 * The service code polls for a listener and used `/bin/sleep 0.25`, which does not exist
 * on Windows. `Atomics.wait` on a private buffer is the one portable synchronous sleep
 * Node has; nothing else can wake it, so it always sleeps the full time.
 */
export function sleepSync(ms: number): void {
	Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms)
}

/**
 * A PowerShell script as `-EncodedCommand` wants it: base64 of UTF-16LE.
 *
 * Not `-Command "<script>"`. Node quotes each argument for the MSVC runtime's rules, and
 * powershell.exe then re-parses its own command line with different ones, so a script
 * containing quotes arrives altered. The encoded form has no quotes to lose.
 */
export const encodePs = (script: string) => Buffer.from(script, 'utf16le').toString('base64')

/** The arguments every PowerShell call here uses. `-NoProfile` because a user's profile
 *  can take seconds and print anything; `-NonInteractive` so a prompt fails instead of
 *  hanging a hidden process forever. */
export const psArgs = (script: string) => ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', encodePs(script)]
