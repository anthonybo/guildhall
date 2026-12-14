/**
 * The terminal hosts this machine has, and the questions that need all of them at once.
 *
 * Everything outside src/terminal/ reaches a terminal through here: which hosts are
 * enabled, which one a session belongs to, and the pane to address. A host is added by
 * importing it and putting it in `ENABLED`; nothing else in the app changes.
 */
import { cmux } from './cmux/index.ts'
import type { Host, HostName, PaneRef, Seat, Shell, Snapshot } from './host.ts'

export type { Host, HostName, KeyName, PaneInfo, PaneRef, Result, Seat, Shell, Snapshot } from './host.ts'

/**
 * The enabled hosts, in order of preference. The first is where a new tab opens and the
 * one asked when nothing says which; when two hosts both claim a session, the earlier wins.
 */
const ENABLED: Host[] = [cmux]

export const hosts = (): readonly Host[] => ENABLED
export const hostOf = (name: HostName | undefined): Host | undefined => ENABLED.find((h) => h.name === name)
/** The host a new tab is opened in. */
export const firstHost = (): Host => ENABLED[0]!

export type Snapshots = { host: Host; snap: Snapshot }[]

/**
 * Which host each workspace id was last seen in, for a caller holding only an id — the
 * room's glance, an old-style `ask(workspace)`. Built only when there is more than one
 * host: with one, every id belongs to it, and this runs on every poll.
 */
let seenIn = new Map<string, HostName>()

/** Every host's snapshot, read once. `collect()` calls this every two seconds. */
export function snapshots(): Snapshots {
	const out = ENABLED.map((host) => ({ host, snap: host.snapshot() }))
	if (ENABLED.length > 1) {
		const m = new Map<string, HostName>()
		for (const { host, snap } of out) for (const at of snap.seats.values()) if (!m.has(at.workspace)) m.set(at.workspace, host.name)
		seenIn = m
	}
	return out
}

/** Session id -> seat, across every host; the earlier host wins a session both claim. */
export function seatsOf(snaps: Snapshots = snapshots()): Map<string, Seat> {
	if (snaps.length === 1) return snaps[0]!.snap.seats
	const m = new Map<string, Seat>()
	for (const { snap } of snaps) for (const [id, at] of snap.seats) if (!m.has(id)) m.set(id, at)
	return m
}

/** Where a session is, by the id its host recorded for it. */
export const seatOf = (sessionId: string, snaps: Snapshots = snapshots()): Seat | undefined => seatsOf(snaps).get(sessionId)

/**
 * Which tab a terminal device belongs to, for a host that knows its panes' ttys (cmux).
 *
 * `ps` reports `ttysNNN`; cmux records `/dev/ttysNNN`. Either is accepted. No tty, or the
 * `??` of a process with no controlling terminal, is never a match.
 */
export function seatOfTty(tty: string, snaps: Snapshots = snapshots()): Seat | undefined {
	if (!tty || tty === '??') return undefined
	for (const { snap } of snaps) {
		const at = snap.byTty.get(tty) ?? snap.byTty.get(`/dev/${tty}`) ?? snap.byTty.get(tty.replace(/^\/dev\//, ''))
		if (at) return at
	}
	return undefined
}

/**
 * Where a process is sitting, when no host recorded its session: by pid, for a host that
 * sees the processes in its panes, then by its terminal device.
 *
 * `tty` is a function so it costs nothing when the pid answers — finding a process's tty
 * is a `ps`, and this runs for every unplaced row on every poll.
 */
export function placeOf(pid: number, tty: () => string, snaps: Snapshots = snapshots()): Seat | undefined {
	for (const { snap } of snaps) {
		const at = snap.byPid.get(pid)
		if (at) return at
	}
	return seatOfTty(tty(), snaps)
}

/** Every pane a session could be started in, across every host. */
export const shellsOf = (snaps: Snapshots = snapshots()): Shell[] => snaps.flatMap(({ snap }) => snap.shells)

/**
 * A seat as the fields a session row carries. One place, so the four ways a row gets
 * its tab cannot disagree about which fields come with it.
 *
 * `host` rides along so a route can send a session's keys back to the terminal it is in;
 * clients ignore it.
 */
export const seatFields = (at: Seat) => ({
	host: at.host,
	tab: at.tab,
	workspace: at.workspace || undefined,
	unread: at.unread,
	surface: at.surface,
	panes: at.panes.length > 1 ? at.panes : undefined,
})

/**
 * The pane to address for a session row, a seat, or a bare workspace id.
 *
 * A row names its host; an id alone is looked up among the workspaces last seen, then
 * given to the first host. Undefined when there is no workspace to address at all.
 */
export function paneOf(s: string | { host?: HostName; workspace?: string; surface?: string }): PaneRef | undefined {
	const p = typeof s === 'string' ? { workspace: s } : s
	// An empty id is no address: every route already treated it as "not in a tab".
	if (!p.workspace) return undefined
	const host = p.host ?? seenIn.get(p.workspace) ?? firstHost().name
	return { host, workspace: p.workspace, ...(p.surface !== undefined ? { surface: p.surface } : {}) }
}

/** Whether a pane's ids are ones its host would take — see `Host.addresses`. */
export function addressable(pane: PaneRef): boolean {
	const host = hostOf(pane.host)
	if (!host) return false
	return host.addresses ? host.addresses(pane) : true
}

/** Fit holds nobody renewed, let go, on every host that holds them. */
export async function sweepFits() {
	for (const h of ENABLED) await h.fit?.sweep?.()
}

/** What a previous server left held when it stopped, let go. */
export async function releaseFits() {
	for (const h of ENABLED) await h.fit?.leftovers?.()
}

/**
 * cmux's own verdict, asked synchronously, for the two places whose output is NAMED for
 * cmux: `--cmux-reach`, which the menu bar runs, and the `cmux` field of a server's
 * announcement. Both are contracts with the Swift app, so they keep their meaning.
 */
export { reach as cmuxReachNow } from './cmux/reach.ts'
