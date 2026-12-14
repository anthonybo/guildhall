/**
 * The OAuth token Claude Code already holds, wherever this platform keeps it.
 *
 * macOS: the login Keychain item `Claude Code-credentials`, falling back to the file for
 * machines without one. Windows and Linux: `~/.claude/.credentials.json` only — Claude
 * Code's documentation says it keeps credentials in the Keychain on macOS and in that
 * file elsewhere. Not verified on a Windows machine; if a future Claude Code encrypts the
 * file there, this reads nothing and the quota simply goes unshown, which is the same
 * answer as being signed out rather than a wrong one.
 *
 * Read at the moment it is needed and never stored, logged or returned anywhere but to
 * the one caller that asks the API about its own account.
 */
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { type Run, run as realRun } from './run.ts'

const tokenIn = (json: string): string | null => {
	const t = JSON.parse(json)?.claudeAiOauth?.accessToken
	return typeof t === 'string' && t ? t : null
}

export function claudeToken(platform: NodeJS.Platform = process.platform, run: Run = realRun, home = os.homedir()): string | null {
	if (platform === 'darwin') {
		try {
			const t = tokenIn(run('security', ['find-generic-password', '-s', 'Claude Code-credentials', '-w'], { timeout: 4000 }))
			if (t) return t
		} catch {}
	}
	try {
		return tokenIn(fs.readFileSync(path.join(home, '.claude', '.credentials.json'), 'utf8'))
	} catch {
		return null
	}
}
