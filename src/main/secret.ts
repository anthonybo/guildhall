/**
 * Read a passcode or password for `--set-passcode` / `--set-control-password`.
 *
 * Both read standard input to its END, which is right for the menu bar app that pipes the
 * value in and wrong for a person: typed at a terminal, Enter did nothing (it waits for
 * Ctrl-D, Ctrl-Z on Windows), the value was echoed as typed, and closing the window to
 * give up saved nothing. That is how the PC's password "took ages" and was lost (B-18).
 *
 * So at a terminal: a prompt, input hidden, Enter saves, Ctrl-C cancels. Piped: unchanged.
 */
import fs from 'node:fs'

/** Feed raw key chunks; returns the line once Enter is seen, `null` on Ctrl-C, else undefined. */
export function lineEditor() {
	let typed = ''
	return (chunk: string): string | null | undefined => {
		for (const ch of chunk) {
			if (ch === '\r' || ch === '\n') return typed
			if (ch === '\x03' || ch === '\x1b') return null
			if (ch === '\x7f' || ch === '\b') typed = typed.slice(0, -1)
			else if (ch >= ' ') typed += ch
		}
		return undefined
	}
}

export async function readSecret(prompt: string): Promise<string | null> {
	const stdin = process.stdin
	if (!stdin.isTTY) return fs.readFileSync(0, 'utf8')
	process.stdout.write(prompt)
	stdin.setRawMode(true)
	stdin.setEncoding('utf8')
	const feed = lineEditor()
	try {
		return await new Promise<string | null>((done) => {
			stdin.on('data', (chunk: string) => {
				const r = feed(chunk)
				if (r !== undefined) done(r)
			})
			stdin.resume()
		})
	} finally {
		stdin.setRawMode(false)
		stdin.pause()
		process.stdout.write('\n')
	}
}
