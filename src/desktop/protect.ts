/**
 * Processes the desktop view will never end (B-34), whatever the request says.
 *
 * The helper already lists only the user's own session, and Windows refuses most of
 * what is protected anyway; this is the part that is ours to refuse: guildhall itself
 * (ending it from its own page would leave nothing to answer), its helper, and the
 * pieces of the user's session whose loss logs them out or blanks the screen.
 */
const NEVER = new Set(['csrss', 'wininit', 'winlogon', 'smss', 'services', 'lsass', 'dwm', 'fontdrvhost', 'sihost', 'system', 'registry'])

/** Why this one may not be ended, or undefined when it may. */
export function protectedReason(p: { pid: number; name: string }, own: readonly number[]): string | undefined {
	if (!Number.isInteger(p.pid) || p.pid <= 4) return 'not a program you can end'
	if (own.includes(p.pid)) return 'that is guildhall itself'
	const name = p.name.toLowerCase().replace(/\.exe$/, '')
	if (NEVER.has(name)) return `${p.name} is part of Windows; ending it would log you out or blank the screen`
	if (/^guildhall/.test(name)) return 'that is part of guildhall'
	return undefined
}
