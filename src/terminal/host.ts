/**
 * The terminal a session runs in, behind one interface: cmux on the Mac, herdr on the
 * Mac, Linux and Windows. Everything that reads a session's screen, types into it, or
 * opens a tab for one goes through a `Host`; nothing outside `src/terminal/` may know
 * which one it is talking to.
 *
 * Why an interface and not a second set of `if (herdr)` branches: guildhall grew around
 * cmux, and its calls were spread over a dozen files (control, ask, fit, reveal, peek,
 * tabs, closed, data). A second terminal added that way would double every one of them,
 * and the third would be unmaintainable. Here a terminal is one folder implementing this
 * file, and the rest of the app does not change when one is added.
 *
 * Both can run at once (a Mac with cmux that is trying herdr), so every pane carries the
 * name of its host, and a session is routed to the host whose snapshot claimed it.
 *
 * What the clients see does not change: a session still has `workspace`, `surface` and
 * `panes[].surface` strings, which the phone and browser hand back unread. For cmux they
 * are UUIDs; for herdr they are its own ids (`w1`, `w1:p2`). The wire format of a screen
 * is cmux's `render_grid`, and a host that reads ANSI text converts to it (see
 * `ansigrid.ts`), so neither client needs a second renderer.
 */

export type HostName = 'cmux' | 'herdr'

export type Result = { ok: true; text: string } | { ok: false; error: string }

/** One pane, addressed the way its own host addresses it. */
export type PaneRef = { host: HostName; workspace: string; surface?: string }

/** One terminal pane in a tab. `dir` is where its shell is: how a client tells a session's
 *  own backlog from another project's in a tab shared by several. */
export type PaneInfo = { surface: string; title: string; dir?: string }

/** Where a session is: the tab, and the pane inside it when that is known. `tab` is the
 *  1-based position shown as ⌘N; a host without positions numbers its tabs in list order. */
export type Seat = {
	host: HostName
	tab: number
	workspace: string
	unread: boolean
	surface?: string
	panes: PaneInfo[]
	/** In `Snapshot.seats`: true when the host sees the session attached to this pane NOW
	 *  (cmux's `terminal.agent`, herdr's `agent_session`), absent when it only remembers
	 *  that the session last ran here (cmux's `resumeBinding`, herdr's remembered id). A
	 *  remembered seat outlives the session leaving, so when two hosts claim one session the
	 *  live one must win — see `seatsOf`. */
	live?: boolean
	/** The host's own reading of the agent in the pane — herdr's `agent_status`: working,
	 *  blocked, idle or done — when it has one. Absent when it does not know, which on
	 *  Windows is always for Qwen Code (see agents/qwen/screen.ts). Never sent to clients:
	 *  `seatFields` picks what a row carries. */
	status?: string
}

/** A pane a new or reopened session could be started in, without opening a new tab. */
export type Shell = {
	at: Seat
	dir: string
	/** Nothing but a shell in the foreground: typing a command into it takes nothing over. */
	idle: boolean
	/** Claude has run in this pane before; a plain shell is never borrowed (it may be yours). */
	hadClaude: boolean
	/** The conversation that was last in it, when the host remembers one. */
	lastSession?: string
}

/** Everything a host knows, read once per poll. Synchronous on purpose: `collect()` runs
 *  every two seconds and must not wait on a process. A host that has to ask a CLI keeps
 *  the last answer and refreshes it in the background. */
export type Snapshot = {
	/** Session id -> its seat, for sessions this host can place. */
	seats: Map<string, Seat>
	/** Claude's process id -> its seat, for a host that can see processes in its panes
	 *  (herdr). Lets a session the registry names by pid be placed without `ps` or a tty. */
	byPid: Map<number, Seat>
	/** A tty -> its seat, for a host that knows its panes' ttys (cmux). */
	byTty: Map<string, Seat>
	shells: Shell[]
}

export const emptySnapshot = (): Snapshot => ({ seats: new Map(), byPid: new Map(), byTty: new Map(), shells: [] })

/** Keys the server accepts from a client, as names; each host maps them to its own. */
export type KeyName = 'up' | 'down' | 'enter' | 'escape' | 'ctrl+enter' | 'shift+tab' | 'ctrl+b' | 'ctrl+o' | 'ctrl+u' | 'tab'

export interface Host {
	readonly name: HostName

	/** Installed and answering. `why` is shown to the person when it is not. */
	reach(): Promise<{ ok: boolean; why?: string }>

	/** The latest snapshot; never blocks (see `Snapshot`). */
	snapshot(): Snapshot

	/** Whether a pane's ids are well formed for this host, checked before anything is spent
	 *  on it. Optional; a host without it is taken to accept any id.
	 *
	 *  Added when cmux moved behind this interface: three host-neutral callers refused a
	 *  malformed id up front — `ask` and `press` before typing, `trustNew` before a minute
	 *  of polling, the room's glance before minting a cache entry — and that check was
	 *  cmux's UUID test. Asking the host keeps those refusals without the callers knowing
	 *  what an id looks like. */
	addresses?(pane: PaneRef): boolean

	/** The screen as cmux's `render_grid` JSON (`{render_grid: {...}}`), whatever the host. */
	grid(pane: PaneRef): Promise<Result>

	/** The screen as plain text, the last `lines` rows: what the send check reads. */
	text(pane: PaneRef, lines: number): Promise<Result>

	/** Literal text, no Enter added. */
	input(pane: PaneRef, text: string): Promise<Result>

	key(pane: PaneRef, key: KeyName): Promise<Result>

	/** Whether the pane is a bare shell at this moment (`Shell.idle`, asked again), checked
	 *  right before a command is typed into it. Required, and false whenever it cannot tell:
	 *  `Shell.idle` may be seconds old — herdr's comes from a background refresh up to ~4s
	 *  old, and a reviewer measured idle=true 1.5s after `sleep 8` started — and typing
	 *  `cd … && claude …` into a vim somebody just opened is the one thing this must not do. */
	idleNow(pane: PaneRef): Promise<boolean>

	/** A new tab in `dir` running `command`. Resolves to the new pane. */
	spawn(dir: string, title: string, command: string): Promise<Result & { pane?: PaneRef }>

	/** Optional abilities. A route asks for one and refuses plainly when it is missing,
	 *  rather than each host pretending. */
	click?(pane: PaneRef, row: number, col: number): Promise<Result>
	/** Show a tab for a moment so the host sizes a pane opened off screen (cmux). */
	reveal?(pane: PaneRef): Promise<string>
	/** Bring the host's tab at a 1-based position to the front (the room's number keys). */
	jump?(position: number): Promise<Result>
	/** Bring this pane's workspace and tab to the front inside the host (a tray row click).
	 *  Raising the host's WINDOW is the caller's job: only it holds the user's click. */
	focus?(pane: PaneRef): Promise<Result>
	/** Hold a pane at a client's size while it is looked at, and let it go. */
	fit?: {
		on(pane: PaneRef, client: string, cols: number, rows: number): Promise<Result>
		off(pane: PaneRef, client: string): Promise<Result>
		/** Let go of every hold nobody has renewed lately, for a client that vanished
		 *  without saying so. The server calls it every ten seconds. Optional, like the two
		 *  below: added for cmux, which never drops a viewer by itself. */
		sweep?(): Promise<void>
		/** On the server starting: let go of whatever a previous server held when it died. */
		leftovers?(): Promise<void>
	}
}
