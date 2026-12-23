/**
 * The login service on Windows: a hidden launcher in the user's Startup folder.
 *
 * **Why not a Scheduled Task**, which is the more obvious answer: `schtasks /SC ONLOGON`
 * needs an elevated prompt for the any-user logon trigger it creates, and a task running
 * node.exe directly opens a console window at every logon. The Startup folder needs no
 * admin, survives a reboot by definition, and a `.vbs` there runs under wscript.exe with
 * no window at all.
 *
 * **launchd's two promises, kept by the script itself:**
 * - KeepAlive: it loops, restarting node whenever it exits.
 * - ThrottleInterval 60: it sleeps 60 s between runs — the floor the plist sets after a
 *   port conflict produced 1,366 restarts in four hours on a Mac.
 * It stops looping once its own file is gone, so removing it is a complete off switch
 * even if killing the running copy failed.
 *
 * **Risk to know about:** Microsoft has deprecated VBScript; it is an on-by-default
 * optional feature in Windows 11 24H2 and slated to be off by default later. When that
 * lands this launcher stops starting, and the replacement is a Startup shortcut to a
 * hidden PowerShell. Not done now because PowerShell flashes a console at logon.
 *
 * NOTHING HERE HAS RUN ON WINDOWS. The script text, the process matching and the kill
 * order are tested against fixtures on a Mac only.
 */
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { logDir, startupDir } from './paths.ts'
import { WinProcs, type Table } from './winprocs.ts'
import { run, runAsync } from './run.ts'
import type { ServiceBackend, ServiceResult } from './service-types.ts'

const NAME = 'guildhall-headless'

/** A VBScript string literal: quotes are doubled, nothing else is special. */
const vbs = (s: string) => `"${s.replace(/"/g, '""')}"`

/**
 * The launcher's text. `cmd /d /s /c ""node" "main" --headless >> "log" 2>&1"`: cmd is
 * there only for the redirection, `/d` skips any AutoRun a user has configured, and `/s`
 * makes cmd strip exactly the outer quote pair so the inner quoted paths survive.
 */
export function launcher(node: string, main: string, log: string): string {
	const cmd = `cmd.exe /d /s /c ""${node}" "${main}" --headless >> "${log}" 2>&1"`
	return [
		`' guildhall's login service, written by \`guildhall --set-serve on\`.`,
		`' It serves the browser view; \`guildhall --set-serve off\` stops and removes it.`,
		`' Deleting this file also stops it the next time it would restart.`,
		'Option Explicit',
		'Dim sh, fso',
		'Set sh = CreateObject("WScript.Shell")',
		'Set fso = CreateObject("Scripting.FileSystemObject")',
		// How the server knows it is the login service (servers.ts).
		'sh.Environment("PROCESS")("GUILDHALL_SERVICE") = "1"',
		'Do',
		// 0 = hidden window, True = wait for it to exit
		`  sh.Run ${vbs(cmd)}, 0, True`,
		'  If Not fso.FileExists(WScript.ScriptFullName) Then Exit Do',
		'  WScript.Sleep 60000',
		'  If Not fso.FileExists(WScript.ScriptFullName) Then Exit Do',
		'Loop',
		'',
	].join('\r\n')
}

/**
 * Characters a path must not carry into that command line. `"` would end a quoted path
 * early and `%` would be expanded by cmd as a variable; neither can be escaped reliably
 * inside `cmd /c`, so such a path is refused with its name rather than half-working.
 */
export const unsafePath = (p: string) => /["%\r\n]/.test(p)

/**
 * The launcher's processes in one table: the wscript running OUR file, and everything
 * under it (cmd, then node). `node` is the one that should hold the port.
 */
export function serviceProcs(table: Table, file: string): { launchers: number[]; tree: number[]; node: number | null } {
	const want = file.toLowerCase()
	const launchers = [...table.values()].filter((p) => /^[wc]script\.exe$/i.test(p.name) && p.command.toLowerCase().includes(want)).map((p) => p.pid)
	const tree: number[] = []
	let node: number | null = null
	const walk = (parent: number) => {
		for (const p of table.values()) {
			if (p.ppid !== parent || tree.includes(p.pid)) continue
			tree.push(p.pid)
			if (/^node(\.exe)?$/i.test(p.name)) node = p.pid
			walk(p.pid)
		}
	}
	for (const l of launchers) walk(l)
	return { launchers, tree, node }
}

export type WinServiceDeps = {
	table: () => Table | undefined
	kill: (pid: number) => void
	launch: (file: string) => void
	startup: () => string
	logs: () => string
	node: string
}

const snapshot = new WinProcs({ run, runAsync, now: Date.now })

const realDeps = (): WinServiceDeps => ({
	table: () => snapshot.now(),
	kill: (pid) => {
		try {
			process.kill(pid)
		} catch {}
	},
	// detached + unref: the launcher must outlive the `--set-serve` command that started it
	launch: (file) => spawn('wscript.exe', [file], { detached: true, stdio: 'ignore', windowsHide: true }).unref(),
	startup: () => startupDir(),
	logs: () => logDir(),
	node: process.execPath,
})

export function windowsService(d: WinServiceDeps = realDeps()): ServiceBackend {
	const file = () => path.win32.join(d.startup(), `${NAME}.vbs`)
	const logFile = () => path.win32.join(d.logs(), `${NAME}.log`)
	const procs = () => {
		const t = d.table()
		return t ? serviceProcs(t, file()) : null
	}
	const stop = (): boolean => {
		const p = procs()
		// No process table (the snapshot failed or timed out): nothing is known to be running
		// or stopped. Said so, rather than letting "off" delete the launcher and report
		// "stopped" while node went on serving (review).
		if (!p) return false
		// The launcher first, so it cannot restart node in the moment between the two kills.
		// Killing a parent on Windows does not kill its children, hence the whole tree.
		for (const pid of [...p.launchers, ...p.tree]) d.kill(pid)
		return true
	}
	return {
		what: 'the Startup folder',
		file,
		logFile,
		loaded: () => (procs()?.launchers.length ?? 0) > 0,
		install(root: string): ServiceResult {
			const main = path.win32.join(root, 'dist', 'main.mjs')
			const bad = [d.node, main, logFile()].find(unsafePath)
			if (bad) return { ok: false, why: `cannot start ${bad} from a Startup script: it contains " or %` }
			try {
				fs.mkdirSync(d.startup(), { recursive: true })
				fs.mkdirSync(d.logs(), { recursive: true })
				// UTF-16LE with a BOM: Windows Script Host reads any other .vbs in the ANSI code
				// page, so UTF-8 garbled a path under a profile like C:\Users\Zoë and node never
				// started (review). A BOM'd UTF-16 file is the one encoding it reads as Unicode.
				fs.writeFileSync(file(), Buffer.from(`\ufeff${launcher(d.node, main, logFile())}`, 'utf16le'))
			} catch (e) {
				return { ok: false, why: `cannot write ${file()}: ${(e as Error).message}` }
			}
			return { ok: true, note: 'written' }
		},
		start(): ServiceResult {
			stop()
			try {
				d.launch(file())
			} catch (e) {
				return { ok: false, why: `wscript would not start ${file()}: ${(e as Error).message}` }
			}
			return { ok: true, note: 'started' }
		},
		stop,
		pid: () => {
			const n = procs()?.node
			return n ? String(n) : null
		},
		// wscript keeps no exit code anyone can read; the log tail says what failed.
		lastExit: () => null,
		// Node took over two seconds to listen on a Mac; Windows is given more, and each poll
		// here costs a netstat and possibly a PowerShell snapshot.
		waitMs: 20_000,
	}
}
