/**
 * The power assertion behind awake.ts, per operating system.
 *
 * Both implementations are a child process whose LIFE is the assertion: it is held while
 * the child runs and released the moment it is killed or exits. That is what lets awake.ts
 * stay one piece of code — raise is spawn, release is kill — and it is also the safety
 * property: each child watches guildhall's pid and exits by itself if guildhall dies
 * without cleaning up, so an assertion can never outlive the app.
 *
 * - **macOS**: `caffeinate -w <pid>`, unchanged.
 * - **Windows**: a hidden PowerShell that calls `SetThreadExecutionState` and then blocks
 *   in `Wait-Process -Id <pid>`. The flags belong to the calling thread and lapse when it
 *   ends, so blocking that same thread is what holds them, and killing the process is a
 *   complete release. Starting it costs a PowerShell start plus an Add-Type compile —
 *   estimated at a second or two of CPU, not measured here — paid only when the room goes
 *   from idle to working, never per poll.
 * - **Linux**: not held. `systemd-inhibit` exists, but nothing there exits when guildhall
 *   does without a wrapper, and an inhibitor that outlives its owner is the failure this
 *   file is built to prevent. Left for someone who can test it.
 */
import { type ChildProcess, spawn } from 'node:child_process'
import { psArgs } from './run.ts'

/**
 * ES_CONTINUOUS | ES_SYSTEM_REQUIRED, plus ES_DISPLAY_REQUIRED when the display is held
 * too — the Windows reading of caffeinate's -ims and -dims. Written in decimal: PowerShell
 * 5.1 reads `0x80000000` as a NEGATIVE Int32, which then fails to convert to the API's uint.
 */
const ES_SYSTEM = 2147483649 // 0x80000001
const ES_SYSTEM_AND_DISPLAY = 2147483651 // 0x80000003

export function windowsHoldScript(display: boolean, pid: number): string {
	return [
		`$k = Add-Type -Name Power -Namespace Guildhall -PassThru -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);'`,
		`[void]$k::SetThreadExecutionState([uint32]${display ? ES_SYSTEM_AND_DISPLAY : ES_SYSTEM})`,
		// -ErrorAction: a pid that is already gone is an immediate, quiet exit — released.
		`Wait-Process -Id ${pid} -ErrorAction SilentlyContinue`,
	].join('\n')
}

/** The command that holds the machine awake on this platform, or null where none does. */
export function holdCommand(display: boolean, pid: number, platform: NodeJS.Platform = process.platform): { cmd: string; args: string[] } | null {
	if (platform === 'darwin') return { cmd: 'caffeinate', args: [display ? '-dims' : '-ims', '-w', String(pid)] }
	if (platform === 'win32') return { cmd: 'powershell.exe', args: psArgs(windowsHoldScript(display, pid)) }
	return null
}

/** Raise the assertion. The returned child IS the assertion; kill it to release. */
export function holdAwake(display: boolean, pid = process.pid): ChildProcess | null {
	const c = holdCommand(display, pid)
	if (!c) return null
	return spawn(c.cmd, c.args, { stdio: 'ignore', windowsHide: true })
}
