/**
 * An agent harness — Claude Code, Codex, Qwen Code — behind one interface, the way
 * src/terminal/host.ts puts cmux and herdr behind one.
 *
 * Everything that differs between harnesses lives in its own folder under src/agents/:
 * where its sessions are registered, how a transcript is read, what its history looks
 * like. What is the same for all of them stays outside: the characters each session is
 * dealt (data/looks.ts), telling two same-named rows apart, and the seat a terminal host
 * reports for a session id.
 *
 * Adding a harness is another folder and one line in agents/index.ts; nothing in the
 * room, the browser or the phone changes, because a row is a row.
 */
import type { Page, Entry } from '../data/history.ts'
import type { Session } from '../data/types.ts'
import type { Seat, Snapshots } from '../terminal/index.ts'

export type AgentName = 'claude' | 'codex' | 'qwen'

/** Which harnesses are switched on for this poll. Claude Code always is. */
export type Flags = { codex?: boolean; qwen?: boolean }

/** What one poll hands every agent, read once and shared. */
export type Poll = {
	now: number
	snaps: Snapshots
	/** Session id -> seat, across every terminal host. */
	tabs: Map<string, Seat>
}

/**
 * One agent's answer for one poll.
 *
 * `deal` is the order this agent's sessions are dealt a character in: each session keeps
 * the look it was first given (data/looks.ts), and a new one gets the next free look in
 * this order. It is separate from `rows` because they are not the same list — a Claude
 * row waiting at a trust prompt is shown but deliberately dealt nothing, and a parked
 * session is folded into the job that took its work.
 */
export type Rows = { rows: Session[]; deal: string[] }

export type History = {
	page(sessionId: string, before?: number, want?: number): Page | null
	after(sessionId: string, after: number): { entries: Entry[]; end: number } | { reset: true } | null
	image?(sessionId: string, ref: string): { bytes: Buffer; type: string } | null
}

export interface Agent {
	readonly name: AgentName
	/** Whether this poll reads it at all. */
	on(flags: Flags): boolean
	/**
	 * Its live sessions, without looks (the caller deals them over every agent at once).
	 * Seats are this agent's to fill when it has a rule of its own for them, as Claude does
	 * by tty; otherwise the caller adds the seat the host reports for the row's id.
	 */
	rows(poll: Poll): Rows
	/** The conversation behind a session, for the history view. `null` when the id is not
	 *  one of this agent's, so the caller can ask the next one. */
	history?: History
}
