/**
 * Starting the desktop capture helper for this platform (feed.ts speaks to it).
 *
 * **Windows:** windows/desktop/Capture.cs, compiled on the machine with the C# compiler
 * Windows ships, for the tray's reason (tray-win32.ts): a program built here from the
 * checkout is the user's own, where a downloaded .exe is what antivirus is right to stop.
 * The .exe is named for a hash of its source, so an update builds a new one and a
 * restart never runs a stale one. Built on first use, off the event loop.
 *
 * **macOS:** not yet. `screencapture` needs a Screen Recording grant and which process
 * macOS asks about under a LaunchAgent is still to be measured (B-07).
 */
import { spawn } from 'node:child_process'
import crypto from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { ROOT } from '../root.ts'
import { cacheDir } from '../platform/paths.ts'
import { cscPath } from '../platform/tray-win32.ts'
import type { Helper } from './feed.ts'

/** The helper's sources (Capture.cs, Procs.cs), in a stable order so the build hash is. */
export const sources = (root = ROOT) => {
	const dir = path.join(root, 'windows', 'desktop')
	return fs
		.readdirSync(dir)
		.filter((f) => f.endsWith('.cs'))
		.sort()
		.map((f) => path.join(dir, f))
}

/** csc's arguments: a console program (no window is ever shown: it is spawned hidden). */
export const cscArgs = (out: string, files: string[]) => [
	'/nologo',
	'/target:exe',
	'/optimize+',
	'/codepage:65001',
	`/out:${out}`,
	'/r:System.dll',
	'/r:System.Drawing.dll',
	'/r:System.Windows.Forms.dll',
	...files,
]

/** Where the build for this exact source lives. */
export const exeFor = (source: string, dir = cacheDir()) =>
	path.win32.join(dir, 'desktop', `guildhall-desktop-${crypto.createHash('sha256').update(source).digest('hex').slice(0, 12)}.exe`)

const run = (cmd: string, args: string[]) =>
	new Promise<{ ok: boolean; out: string }>((done) => {
		const p = spawn(cmd, args, { windowsHide: true })
		let out = ''
		p.stdout.on('data', (b) => (out += b))
		p.stderr.on('data', (b) => (out += b))
		p.on('error', (e) => done({ ok: false, out: e.message }))
		p.on('exit', (code) => done({ ok: code === 0, out: out.trim() }))
	})

async function build(): Promise<string> {
	const files = sources()
	const exe = exeFor(files.map((f) => fs.readFileSync(f, 'utf8')).join('\0'))
	if (fs.existsSync(exe)) return exe
	const csc = cscPath()
	if (!csc) throw new Error('no C# compiler on this PC (.NET Framework 4 is missing)')
	fs.mkdirSync(path.dirname(exe), { recursive: true })
	const r = await run(csc, cscArgs(exe, files))
	if (!r.ok) throw new Error(`the capture helper did not build: ${r.out.split('\n').slice(-3).join(' ')}`)
	// Older builds are left for a restart to stop using; they are a few KB each.
	return exe
}

export async function startHelper(platform: NodeJS.Platform = process.platform, env: NodeJS.ProcessEnv = process.env): Promise<Helper | string> {
	// A stand-in that speaks the same protocol (tools/fake-desktop-helper.mjs), so the
	// desktop view and process list can be driven on a Mac: the iPhone app's UI tests,
	// and anyone working on the browser side without a PC. Set only by whoever starts
	// the server; it runs with the server's own rights, as the real helper does.
	const fake = env.GUILDHALL_DESKTOP_HELPER
	if (platform !== 'win32' && !fake) return 'not on this computer yet: the desktop view and process list are Windows only for now'
	try {
		const exe = fake ? process.execPath : await build()
		// No `detached`: the helper belongs to this server, and its stdin is the leash.
		const child = spawn(exe, fake ? [fake] : [], { windowsHide: true, stdio: ['pipe', 'pipe', 'ignore'] })
		// An unhandled 'error' (antivirus deleting the .exe, say) would take the whole
		// server down; as an exit, the feed just stops and the view says so.
		child.on('error', () => child.emit('exit'))
		child.stdin.on('error', () => {})
		return child
	} catch (e) {
		return (e as Error).message
	}
}
