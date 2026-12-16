/**
 * The Windows tray app: built on the machine, started at logon. The Mac's menu bar app,
 * for Windows (windows/tray/*.cs).
 *
 * **Built here rather than shipped**, as the Mac app is: an unsigned .exe downloaded from
 * somewhere is exactly what SmartScreen and antivirus are right to stop, while one compiled
 * on the machine from source in the checkout is the user's own build. And it needs
 * nothing installed: every Windows 10 and 11 carries .NET Framework 4.8 and its C#
 * compiler (`csc.exe`, C# 5), so `guildhall --set-tray on` is the whole setup.
 *
 * **Started like the login service** (service-win32.ts): a `.vbs` in the user's Startup
 * folder, no window, no admin. It restarts the tray if it crashes and stops when the tray
 * exits normally, which is the Mac agent's `KeepAlive { SuccessfulExit: false }`: Quit
 * means quit, a crash comes back.
 *
 * The running tray is told to quit (`--quit`, a named event it waits on) before the .exe
 * is rebuilt, because Windows will not overwrite a running program.
 */
import { spawn, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { ROOT } from '../root.ts'
import { configPath } from '../config.ts'
import { cacheDir, startupDir } from './paths.ts'

export const TRAY = 'guildhall-tray'

type Env = Record<string, string | undefined>

/** The C# compiler that ships with .NET Framework 4.x, 64-bit first. */
export function cscPath(env: Env = process.env, exists: (p: string) => boolean = fs.existsSync): string | null {
	const win = env.WINDIR || env.SystemRoot || 'C:\\Windows'
	for (const fw of ['Framework64', 'Framework']) {
		const p = path.win32.join(win, 'Microsoft.NET', fw, 'v4.0.30319', 'csc.exe')
		if (exists(p)) return p
	}
	return null
}

/** The tray's sources, in a stable order so a rebuild is reproducible. */
export const sources = (root = ROOT) => {
	const dir = path.join(root, 'windows', 'tray')
	return fs
		.readdirSync(dir)
		.filter((f) => f.endsWith('.cs'))
		.sort()
		.map((f) => path.join(dir, f))
}

/** csc's arguments. WinForms for the tray and its panel, Web.Extensions for JSON. */
export const cscArgs = (out: string, files: string[]) => [
	'/nologo',
	'/target:winexe',
	'/optimize+',
	'/codepage:65001',
	`/out:${out}`,
	'/r:System.dll',
	'/r:System.Core.dll',
	'/r:System.Drawing.dll',
	'/r:System.Windows.Forms.dll',
	'/r:System.Web.Extensions.dll',
	...files,
]

/** Where the built .exe lives: the per-user cache, since it is rebuilt from source. */
export const exePath = (dir = cacheDir()) => path.win32.join(dir, 'tray', `${TRAY}.exe`)

/** A VBScript string literal: quotes are doubled, nothing else is special. */
const vbs = (s: string) => `"${s.replace(/"/g, '""')}"`

/**
 * The Startup launcher. No cmd.exe (the tray writes its own log), so the command line is
 * just the .exe and its arguments. Exit 0 is Quit; anything else is a crash, retried after
 * 10 s, the Mac agent's throttle.
 */
export function launcher(exe: string, node: string, main: string, config: string): string {
	const cmd = `"${exe}" --node "${node}" --entry "${main}" --config "${config}"`
	return [
		`' guildhall's tray icon, written by \`guildhall --set-tray on\`.`,
		`' \`guildhall --set-tray off\` stops and removes it. Deleting this file also stops it.`,
		'Option Explicit',
		'Dim sh, fso, rc',
		'Set sh = CreateObject("WScript.Shell")',
		'Set fso = CreateObject("Scripting.FileSystemObject")',
		'Do',
		// 0 = hidden window, True = wait for it to exit
		`  rc = sh.Run(${vbs(cmd)}, 0, True)`,
		'  If rc = 0 Then Exit Do',
		'  If Not fso.FileExists(WScript.ScriptFullName) Then Exit Do',
		'  WScript.Sleep 10000',
		'  If Not fso.FileExists(WScript.ScriptFullName) Then Exit Do',
		'Loop',
		'',
	].join('\r\n')
}

/** Characters that cannot go inside a quoted path on that command line. */
const unsafe = (p: string) => /["\r\n]/.test(p)

export type TrayDeps = {
	csc: () => string | null
	compile: (csc: string, args: string[]) => { ok: boolean; out: string }
	quit: (exe: string) => void
	launch: (file: string) => void
	startup: () => string
	exe: () => string
	node: string
	main: string
	config: string
	files: () => string[]
}

const realDeps = (): TrayDeps => ({
	csc: () => cscPath(),
	compile: (csc, args) => {
		const r = spawnSync(csc, args, { encoding: 'utf8', windowsHide: true })
		return { ok: r.status === 0, out: `${r.stdout ?? ''}${r.stderr ?? ''}${r.error ? r.error.message : ''}`.trim() }
	},
	// Signals the running tray's quit event and waits for it to let go (Program.cs).
	quit: (exe) => {
		if (fs.existsSync(exe)) spawnSync(exe, ['--quit'], { windowsHide: true, timeout: 10_000 })
	},
	launch: (file) => spawn('wscript.exe', [file], { detached: true, stdio: 'ignore', windowsHide: true }).unref(),
	startup: () => startupDir(),
	exe: () => exePath(),
	node: process.execPath,
	main: path.join(ROOT, 'dist', 'main.mjs'),
	config: path.dirname(configPath()),
	files: () => sources(),
})

export type TrayResult = { ok: true; note: string } | { ok: false; why: string }

/** Build the tray, put it in Startup, and start it. Safe to run again: it rebuilds. */
export function trayOn(d: TrayDeps = realDeps()): TrayResult {
	const csc = d.csc()
	if (!csc) return { ok: false, why: 'no C# compiler found: .NET Framework 4 should be part of Windows (C:\\Windows\\Microsoft.NET\\Framework64\\v4.0.30319\\csc.exe)' }
	const exe = d.exe()
	const bad = [exe, d.node, d.main, d.config].find(unsafe)
	if (bad) return { ok: false, why: `cannot start the tray with ${bad} on its command line: it contains a quote` }
	d.quit(exe)
	try {
		fs.mkdirSync(path.dirname(exe), { recursive: true })
	} catch (e) {
		return { ok: false, why: `cannot create ${path.dirname(exe)}: ${(e as Error).message}` }
	}
	const built = d.compile(csc, cscArgs(exe, d.files()))
	if (!built.ok) return { ok: false, why: `the tray did not build:\n${built.out}` }
	const file = path.join(d.startup(), `${TRAY}.vbs`)
	try {
		fs.mkdirSync(d.startup(), { recursive: true })
		// UTF-16LE with a BOM, as for the login service: the only encoding Windows Script Host
		// reads as Unicode, so a profile path like C:\Users\Zoë survives.
		fs.writeFileSync(file, Buffer.from(`\ufeff${launcher(exe, d.node, d.main, d.config)}`, 'utf16le'))
	} catch (e) {
		return { ok: false, why: `cannot write ${file}: ${(e as Error).message}` }
	}
	try {
		d.launch(file)
	} catch (e) {
		return { ok: false, why: `wscript would not start ${file}: ${(e as Error).message}` }
	}
	return { ok: true, note: `tray built and started; it starts at logon from ${file}` }
}

/** Stop the tray and take it out of Startup. The built .exe is left; it is only a cache. */
export function trayOff(d: TrayDeps = realDeps()): TrayResult {
	const file = path.join(d.startup(), `${TRAY}.vbs`)
	try {
		fs.rmSync(file, { force: true })
	} catch (e) {
		return { ok: false, why: `cannot remove ${file}: ${(e as Error).message}` }
	}
	d.quit(d.exe())
	return { ok: true, note: 'tray stopped and removed from Startup' }
}
