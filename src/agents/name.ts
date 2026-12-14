/**
 * What to call a session that runs in the user's home folder.
 *
 * A session's name is its working folder's name. On the PC every session ran in the home
 * folder (C:\Users\<user>), so every row in the app read the same short user name and
 * nothing said which chat was which (2026-12-14). The home folder is not a project, so a
 * session there is named after what it works on: the subfolder it writes or works in when
 * there is one, else the opening words of its conversation's title.
 *
 * Sessions in a real project folder are unaffected.
 */
import os from 'node:os'
import path from 'node:path'

/** The home folder itself, however the path is spelled (case and a trailing separator, on Windows). */
export function isHome(cwd: string, home = os.homedir(), platform = process.platform): boolean {
	if (!cwd || !home) return false
	const norm = (p: string) => {
		const s = path.resolve(p).replace(/[\\/]+$/, '')
		return platform === 'win32' || platform === 'darwin' ? s.toLowerCase() : s
	}
	return norm(cwd) === norm(home)
}

/** The first few words of a title, short enough for a row's headline. */
export function shortTitle(title: string | undefined, max = 28): string | undefined {
	const t = (title ?? '').replace(/\s+/g, ' ').trim()
	if (!t) return undefined
	if (t.length <= max) return t
	const cut = t.slice(0, max)
	// The cut landed exactly at the end of a word: keep that word.
	const at = t[max] === ' ' ? max : cut.lastIndexOf(' ')
	return `${(at > 12 ? cut.slice(0, at) : cut).replace(/[\s,.;:!?-]+$/, '')}…`
}

/** A home-folder session's name, from the best thing known about it; `base` otherwise. */
export function homeName(cwd: string, hints: { work?: string; title?: string; given?: string }, base: string, home?: string): string {
	if (!isHome(cwd, home)) return base
	return hints.work || shortTitle(hints.title) || hints.given || base
}
