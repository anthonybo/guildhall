/**
 * Showing a tab for a moment, so cmux gives a pane opened off screen its real size.
 *
 * cmux sizes a terminal only when its tab is drawn. A backlog pane opened from the phone
 * — `/backlog` sent to a session whose tab the Mac was not showing — sat at 99x35 beside a
 * chat still at its pre-split 84 columns, so the phone, which draws a pane at its true
 * width, scrolled sideways. The same plugin's pane in a tab that was on screen was 50 wide.
 * Selecting the tab for 2 s and selecting the old one again made it 51x60 (measured
 * 2026-12-05); nothing else about the tab changed.
 *
 * That moves the Mac's screen, so only when nobody is using it: two minutes without a key
 * or the mouse. Once per pane — a pane keeps its size after it is drawn — and never for a
 * tab already on screen, which is drawn and right.
 */
import { execFile } from 'node:child_process'
import { run } from './control.ts'

const UUID = /^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/i
/** Untouched this long, the Mac is not being looked at. */
export const AWAY_MS = 120_000
/** How long the tab is shown. 2 s is what was measured to work. */
export const SHOW_MS = 2_000

type Io = {
	/** Since the last key or mouse movement on the Mac, or null if it cannot be read. */
	idleMs: () => Promise<number | null>
	/** The tab the Mac is showing. */
	current: () => Promise<string | null>
	select: (workspace: string) => Promise<boolean>
	wait: (ms: number) => Promise<void>
}

/** HIDIdleTime, in nanoseconds, from the HID system: the same clock the screensaver uses. */
function idleMs(): Promise<number | null> {
	return new Promise((done) =>
		execFile('/usr/sbin/ioreg', ['-c', 'IOHIDSystem', '-d', '4'], { timeout: 3000, maxBuffer: 1 << 20 }, (err, out) => {
			const m = !err && /"HIDIdleTime" = (\d+)/.exec(String(out))
			done(m ? Number(m[1]) / 1e6 : null)
		}),
	)
}

/**
 * Asked with no caller context: from inside a cmux pane cmux answers with the CALLER's
 * tab, not the one on screen (measured: `current-workspace` from this repo's pane named
 * the Guildhall tab while IPTV was showing). The headless service has none, and anything
 * that does is refused rather than trusted.
 */
async function current(): Promise<string | null> {
	if (process.env.CMUX_WORKSPACE_ID) return null
	const r = await run(['rpc', 'workspace.current', '{}'])
	if (!r.ok) return null
	try {
		const id = String(JSON.parse(r.text).workspace_id ?? '')
		return UUID.test(id) ? id : null
	} catch {
		return null
	}
}

const select = async (workspace: string) => UUID.test(workspace) && (await run(['rpc', 'workspace.select', JSON.stringify({ workspace_id: workspace })])).ok

const real: Io = { idleMs, current, select, wait: (ms) => new Promise((r) => setTimeout(r, ms)) }

/** Panes already drawn, or being drawn now. */
const sized = new Set<string>()

/**
 * Show `workspace` for a moment if `surface` in it has never been drawn. Resolves to what
 * it did, for the tests; callers do not wait for it.
 */
export async function sizeOffScreen(workspace: string, surface: string, io: Io = real): Promise<'shown' | 'on screen' | 'in use' | 'skipped'> {
	if (!UUID.test(workspace) || !UUID.test(surface) || sized.has(surface)) return 'skipped'
	sized.add(surface)
	const was = await io.current()
	if (!was) return sized.delete(surface), 'skipped'
	if (was.toUpperCase() === workspace.toUpperCase()) return 'on screen'
	const idle = await io.idleMs()
	// In use, or unknown: leave the screen alone and try again on the next look.
	if (idle === null || idle < AWAY_MS) return sized.delete(surface), 'in use'
	if (!(await io.select(workspace))) return sized.delete(surface), 'skipped'
	await io.wait(SHOW_MS)
	// Put it back even if this one fails; a second try costs nothing.
	if (!(await io.select(was))) await io.select(was)
	return 'shown'
}

/** For the tests: forget which panes were sized. */
export const forgetSized = () => sized.clear()
