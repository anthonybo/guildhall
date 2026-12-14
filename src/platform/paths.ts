/**
 * Where an operating system expects an app's disposable files and logs.
 *
 * Settings and secrets stay in `~/.config/guildhall` on every platform — config.ts,
 * auth.ts and friends own that, and moving it would split one person's settings across
 * two folders the first time they upgraded. This file is only for what is safe to delete.
 *
 * Every function takes the platform and environment as arguments so the Windows answers
 * can be tested on a Mac; `path.win32` is used for them explicitly, because the `path`
 * a Mac test gets is posix and would join `C:\Users\me` with forward slashes.
 */
import os from 'node:os'
import path from 'node:path'

type Env = Record<string, string | undefined>

/**
 * `%LOCALAPPDATA%` on Windows — but only for the real home. A caller that points `home` at
 * a test fixture (ledgercache.ts does, through GUILDHALL_HOME) must get a cache inside the
 * fixture; following the environment there would write the real machine's cache from a
 * test, which is the exact accident GUILDHALL_HOME exists to prevent.
 */
function localAppData(home: string, env: Env): string {
	return home === os.homedir() && env.LOCALAPPDATA ? env.LOCALAPPDATA : path.win32.join(home, 'AppData', 'Local')
}

/** The per-user cache folder for guildhall: deleting it costs one slow start, nothing else. */
export function cacheDir(home = os.homedir(), platform: NodeJS.Platform = process.platform, env: Env = process.env): string {
	if (platform === 'darwin') return path.posix.join(home, 'Library', 'Caches', 'guildhall')
	if (platform === 'win32') return path.win32.join(localAppData(home, env), 'guildhall')
	return path.posix.join(env.XDG_CACHE_HOME && home === os.homedir() ? env.XDG_CACHE_HOME : path.posix.join(home, '.cache'), 'guildhall')
}

/**
 * Where the login service writes its log. Never /tmp on any platform: it is
 * world-readable, and project and session names would be visible to every local user
 * (the reason contrib/dev.guildhall.headless.plist gives for ~/Library/Logs).
 */
export function logDir(home = os.homedir(), platform: NodeJS.Platform = process.platform, env: Env = process.env): string {
	if (platform === 'darwin') return path.posix.join(home, 'Library', 'Logs')
	if (platform === 'win32') return path.win32.join(localAppData(home, env), 'guildhall', 'logs')
	return path.posix.join(cacheDir(home, platform, env), 'logs')
}

/**
 * The current user's Startup folder, which Windows runs at logon with no admin rights.
 * `%APPDATA%` is Roaming; the fallback is where it lives when the variable is missing.
 */
export function startupDir(home = os.homedir(), env: Env = process.env): string {
	const roaming = home === os.homedir() && env.APPDATA ? env.APPDATA : path.win32.join(home, 'AppData', 'Roaming')
	return path.win32.join(roaming, 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Startup')
}
