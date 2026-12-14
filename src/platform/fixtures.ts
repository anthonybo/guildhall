/**
 * Process-table output for the platform tests, shared so the Windows and macOS tests read
 * the same machine. Imported only by tests.
 *
 * None of this was captured on Windows — there is no Windows machine here. It follows the
 * documented formats, and the tab-separated lines SNAPSHOT_SCRIPT prints, so it proves the
 * parsing and the rules built on it, not that a real Windows prints exactly this.
 */
import { WinProcs } from './winprocs.ts'

export const T0 = Date.UTC(2026, 11, 13, 9, 0, 0)
export const LEAD = 'aaaaaaaa-1111-2222-3333-444444444444'
export const RESUMED = '0123abcd-1111-2222-3333-444455556666'
export const VBS = 'C:\\Users\\TEST-ONLY\\AppData\\Roaming\\Microsoft\\Windows\\Start Menu\\Programs\\Startup\\guildhall-headless.vbs'

/**
 * wscript -> cmd -> node (700 -> 800 -> 900) is the login service; 1100 a dev watcher
 * and 1200 its server; 2000 a session, 2100 a teammate. Round pids, the convention
 * check-personal reads as "invented" rather than copied off a real run.
 */
export const SNAPSHOT = [
	`0\t0\t0\tSystem Idle Process\t`,
	`4\t0\t${T0 - 9e6}\tSystem\t`,
	`700\t600\t${T0 - 6e6}\twscript.exe\t"C:\\Windows\\System32\\WScript.exe" "${VBS}"`,
	`800\t700\t${T0 - 6e6}\tcmd.exe\tcmd.exe /d /s /c ""C:\\Program Files\\nodejs\\node.exe" "C:\\src\\guildhall\\dist\\main.mjs" --headless >> "C:\\log.log" 2>&1"`,
	`900\t800\t${T0 - 6e6}\tnode.exe\t"C:\\Program Files\\nodejs\\node.exe" C:\\src\\guildhall\\dist\\main.mjs --headless`,
	`1100\t1500\t${T0 - 5e6}\tnode.exe\t"C:\\Program Files\\nodejs\\node.exe" C:\\src\\guildhall\\tools\\serve.mjs --port 4400`,
	`1200\t1100\t${T0 - 5e6}\tnode.exe\t"C:\\Program Files\\nodejs\\node.exe" C:\\src\\guildhall\\dist\\main.mjs --headless --port 4400`,
	`2000\t1500\t${T0 - 60_000}\tclaude.exe\t"C:\\Users\\TEST-ONLY\\.local\\bin\\claude.exe" --resume ${RESUMED}`,
	`2100\t1500\t${T0 - 30_000}\tclaude.exe\tC:\\Users\\TEST-ONLY\\.local\\bin\\claude.exe --agent-id x@t --agent-name x --team-name t --agent-color blue --parent-session-id ${LEAD}`,
	`2200\t4\t${T0}\tsvchost.exe\t`,
	'',
].join('\r\n')

/** `netstat -ano`: node 900 listens dual-stack on 4319, as `listen(port)` binds. */
export const NETSTAT = `
Active Connections

  Proto  Local Address          Foreign Address        State           PID
  TCP    0.0.0.0:135            0.0.0.0:0              LISTENING       1300
  TCP    127.0.0.1:43190        127.0.0.1:4319         ESTABLISHED     7000
  TCP    192.168.1.20:4319      192.168.1.30:51000     ESTABLISHED     900
  TCP    [::]:4319              [::]:0                 LISTENING       900
  UDP    0.0.0.0:4319           *:*                                    600
`

export const TASKLIST_NODE = '"node.exe","900","Console","1","52,344 K"\r\n'
export const TASKLIST_NONE = 'INFO: No tasks are running which match the specified criteria.\r\n'

/** A snapshot cache whose PowerShell is the fixture, answering async calls only when told. */
export function fakeWin() {
	const calls: string[] = []
	let pending: ((err: Error | null, out: string) => void) | null = null
	let clock = T0
	const win = new WinProcs({
		run: (cmd) => {
			calls.push(`sync ${cmd}`)
			return SNAPSHOT
		},
		runAsync: (cmd, _args, _opts, done) => {
			calls.push(`async ${cmd}`)
			pending = done
		},
		now: () => clock,
	})
	return {
		win,
		calls,
		answer: (err: Error | null = null) => pending?.(err, err ? '' : SNAPSHOT),
		tick: (ms: number) => (clock += ms),
	}
}
