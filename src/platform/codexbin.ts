/**
 * Where the codex CLI is, and how to start it without a shell.
 *
 * Resolved rather than assumed, for the same reason cmux is: launchd starts this program
 * with almost no environment, so PATH is not usable on the Mac.
 *
 * Windows is the harder half. `npm i -g @openai/codex` installs `codex.cmd`, and
 * `execFile('codex')` cannot start that — libuv only tries `.exe` and `.com`, so it fails
 * with ENOENT — and since Node's fix for CVE-2024-27980 a `.cmd` refuses to run at all
 * without `shell: true`. A shell is not acceptable here: the message somebody typed is an
 * argument, and cmd.exe would interpret it. `execTool` in run.ts takes the shell route only
 * because it refuses every argument that is not a plain word, which a message never is.
 *
 * So on Windows this skips the shim and starts what the shim starts: `node codex.js`. That
 * script finds the native binary and runs it with `spawn(binary, argv)` — no shell anywhere
 * (checked in @openai/codex 0.177.4, bin/codex.js) — so the message travels as one argv
 * element the whole way. A `codex.exe` on PATH (a native install) is used directly.
 */
import path from 'node:path'

export type CodexCommand = { file: string; pre: string[] }

type Env = Record<string, string | undefined>

/** The npm package's own entry point, relative to an npm global prefix directory. */
const NPM_ENTRY = ['node_modules', '@openai', 'codex', 'bin', 'codex.js']

export function codexCommand(
	platform: NodeJS.Platform = process.platform,
	env: Env = process.env,
	exists: (p: string) => boolean,
	node: string = process.execPath,
): CodexCommand {
	const set = env.GUILDHALL_CODEX
	if (platform !== 'win32') {
		if (set) return { file: set, pre: [] }
		const home = env.HOME ?? ''
		for (const c of [`${home}/.local/bin/codex`, '/usr/local/bin/codex', '/opt/homebrew/bin/codex']) {
			if (exists(c)) return { file: c, pre: [] }
		}
		return { file: 'codex', pre: [] } // fall back to PATH; the caller reports the failure either way
	}
	const w = path.win32
	if (set) return /\.[cm]?js$/i.test(set) ? { file: node, pre: [set] } : { file: set, pre: [] }
	// %APPDATA%\npm is npm's default global prefix and is listed first because a Startup
	// launcher's PATH is not guaranteed to include it; the rest of PATH covers nvm-windows
	// and a custom prefix, where the shim and its node_modules sit side by side.
	const dirs = [env.APPDATA && w.join(env.APPDATA, 'npm'), ...(env.PATH ?? '').split(';')].filter((d): d is string => !!d)
	for (const d of dirs) {
		const exe = w.join(d, 'codex.exe')
		if (exists(exe)) return { file: exe, pre: [] }
		const js = w.join(d, ...NPM_ENTRY)
		if (exists(js)) return { file: node, pre: [js] }
	}
	return { file: 'codex', pre: [] }
}
