/**
 * The Windows process table, which has no `ps`.
 *
 * What guildhall needs about a process — its full command line, its parent, when it
 * started — is only in WMI on Windows. `tasklist` is a native exe and cheap, but it prints
 * image names and memory, never a command line, and a Claude Code teammate is recognised
 * by its `--parent-session-id` argument. So the command lines come from
 * `Get-CimInstance Win32_Process` in PowerShell.
 *
 * **That is expensive, which decides the whole shape of this file.** powershell.exe's cold
 * start plus one CIM query is commonly quoted at 0.5-1 s wall and a few hundred cpu-ms. NOT
 * measured here: this was written on a Mac, so treat the figure as an estimate until
 * someone times it on Windows. Against a 12 cpu-ms poll budget, even a tenth of it per tick
 * would be the 30-second-TTL mistake this repo has already paid for once. So:
 *
 * - **One query lists everything**, and every question is answered from that table.
 * - **Asynchronous on the poll path.** `latest()` never blocks; a caller that gets
 *   `undefined` asks again on its next tick, by which time the table has usually landed.
 * - **Never more often than every `MIN_GAP`**, whoever asks. Nothing on the poll needs it
 *   in steady state — every caller caches per pid — so this only bounds a pathological case.
 * - **Synchronous only behind a button**: `now()` is for the stop button and the service
 *   switch, where a second's wait is a click's worth and an answer is required.
 */
import { type Run, type RunAsync, psArgs } from './run.ts'

export type WinProc = { pid: number; ppid: number; started: number; name: string; command: string }
export type Table = Map<number, WinProc>

/**
 * One line per process, tab-separated, command line LAST so a tab inside it (there should
 * be none; they are replaced anyway) could only ever corrupt its own field.
 *
 * - UTF-8 output, or a project path with an accent arrives in the OEM code page and no
 *   longer matches the path Claude Code wrote into its registry.
 * - `-Property` so WMI fetches five columns instead of every one Win32_Process has.
 * - CreationDate as epoch ms through `[DateTimeOffset]`, which applies the local offset;
 *   printing the DateTime itself would be culture-formatted local time, which is the
 *   timezone trap registry.ts already documents for `ps`.
 * - A process we may not inspect (another user's, a protected one) has a null
 *   CommandLine; it is printed empty rather than dropped, so its pid still answers
 *   "who is this" with at least a name.
 */
export const SNAPSHOT_SCRIPT = [
	'[Console]::OutputEncoding = [Text.Encoding]::UTF8',
	'Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,CreationDate,Name,CommandLine | ForEach-Object {',
	'  $t = 0; if ($_.CreationDate) { $t = ([DateTimeOffset]$_.CreationDate).ToUnixTimeMilliseconds() }',
	"  $c = ''; if ($_.CommandLine) { $c = $_.CommandLine -replace '[\\r\\n\\t]', ' ' }",
	'  "$($_.ProcessId)`t$($_.ParentProcessId)`t$t`t$($_.Name)`t$c"',
	'}',
].join('\n')

export function parseSnapshot(out: string): Table {
	const table: Table = new Map()
	for (const line of out.split(/\r?\n/)) {
		const [pid, ppid, started, name, ...rest] = line.split('\t')
		const p = Number(pid)
		if (!line.trim() || !Number.isInteger(p) || p <= 0 || name === undefined) continue
		table.set(p, { pid: p, ppid: Number(ppid) || 0, started: Number(started) || 0, name, command: rest.join('\t').trim() })
	}
	return table
}

/**
 * A floor between snapshots. Unmeasured, like the cost above: chosen so that even a
 * caller asking every 2 s poll costs at most one PowerShell per 30 s — roughly 1% of a core
 * at the estimated cost — rather than one per tick.
 */
export const MIN_GAP = 30_000

export type WinDeps = { run: Run; runAsync: RunAsync; now: () => number; minGap?: number }

export class WinProcs {
	private snap: { at: number; procs: Table } | undefined
	private pending = false
	private lastAsk = -Infinity
	constructor(private deps: WinDeps) {}

	/**
	 * The table, if one was taken at or after `since`; otherwise start one and say
	 * `undefined` — "not known yet", which every caller must treat differently from "no
	 * such process". `since` is what keeps a table taken BEFORE a process started from
	 * reporting it gone.
	 */
	latest(since: number): Table | undefined {
		if (this.snap && this.snap.at >= since) return this.snap.procs
		this.refresh()
		return undefined
	}

	/** Blocking. For a button press only — see the file comment. */
	now(): Table | undefined {
		const at = this.deps.now()
		try {
			const procs = parseSnapshot(this.deps.run('powershell.exe', psArgs(SNAPSHOT_SCRIPT), { timeout: 15_000, maxBuffer: 32 << 20 }))
			this.snap = { at, procs }
			return procs
		} catch {
			return undefined
		}
	}

	private refresh() {
		const at = this.deps.now()
		if (this.pending || at - this.lastAsk < (this.deps.minGap ?? MIN_GAP)) return
		this.pending = true
		this.lastAsk = at
		// Stamped with when it was ASKED, not when it answered: a process that started during
		// the query may be missing, so the table must not claim to be newer than its start.
		this.deps.runAsync('powershell.exe', psArgs(SNAPSHOT_SCRIPT), { timeout: 15_000, maxBuffer: 32 << 20 }, (err, out) => {
			this.pending = false
			if (!err) this.snap = { at, procs: parseSnapshot(out) }
		})
	}
}

/**
 * The program a Windows command line runs, without quotes, directory or `.exe` — so
 * `"C:\Users\me\.local\bin\claude.exe" --resume …` is `claude`, the same word `ps` gives on
 * a Mac. Handles both quoted and bare first tokens; Windows does not require quotes when
 * the path has no spaces.
 */
export function programOf(command: string): { program: string; args: string } {
	const c = command.trim()
	const m = c.startsWith('"') ? /^"([^"]*)"\s*(.*)$/s.exec(c) : /^(\S+)\s*(.*)$/s.exec(c)
	if (!m) return { program: '', args: '' }
	const base = m[1].split(/[\\/]/).pop() ?? ''
	return { program: base.replace(/\.(exe|cmd|bat)$/i, ''), args: m[2] }
}

/**
 * Who is listening on a TCP port, from `netstat -ano`.
 *
 * Listening rows are recognised by their foreign address (`0.0.0.0:0` or `[::]:0`), NOT by
 * the word LISTENING: netstat localises its state column, so on a German Windows it reads
 * ABHÖREN and a match on the English word would find nothing, forever, silently.
 * Both families are read because Node's `listen(port)` with no host binds `[::]`.
 */
export function parseNetstat(out: string, port: number): number | null {
	for (const line of out.split(/\r?\n/)) {
		const m = /^\s*TCP\s+(\S+)\s+(\S+)\s+\S+\s+(\d+)\s*$/i.exec(line)
		if (!m) continue
		const [, local, foreign, pid] = m
		if (!local.endsWith(`:${port}`)) continue
		if (foreign !== '0.0.0.0:0' && foreign !== '[::]:0') continue
		return Number(pid)
	}
	return null
}

/**
 * The image name for a pid from `tasklist /fi "PID eq N" /fo csv /nh`:
 * `"node.exe","5678","Console","1","52,344 K"`. No match prints an INFO line, localised,
 * so the answer is taken only from a row whose pid column is the one asked about.
 */
export function parseTasklist(out: string, pid: number): string | null {
	for (const line of out.split(/\r?\n/)) {
		const cols = [...line.matchAll(/"([^"]*)"/g)].map((m) => m[1])
		if (cols.length >= 2 && Number(cols[1]) === pid) return cols[0]
	}
	return null
}
