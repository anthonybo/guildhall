/**
 * The other panes in a session's tab, one tap away from the chat.
 *
 * A tab can be split: a project can have Claude on one side and a backlog TUI on the
 * other. The panel used to show whichever pane cmux had focused — usually the
 * backlog — so the chat could not be read from a phone at all. Now the session's own
 * pane is always what opens, and the rest of the tab is a row of chips above it.
 *
 * Viewing only. Messages and the prompt keys always go to the session's own pane,
 * whichever is on screen — a backlog that took typed text meant for Claude would be
 * the same bug pointing the other way.
 */
import { tap } from './dom.ts'

export type PaneInfo = { surface: string; title: string; dir?: string }

const isBacklog = (p: PaneInfo) => /backlog/i.test(p.title)
/** One folder inside the other: Claude can be a level down from where the backlog opened. */
const sameProject = (a: PaneInfo, b: PaneInfo | undefined) =>
	!!a.dir && !!b?.dir && (a.dir === b.dir || a.dir.startsWith(b.dir + '/') || b.dir.startsWith(a.dir + '/'))

/**
 * The session's own panes (its backlog first) and the rest of the tab. In a tab shared by
 * several projects the backlog was the last chip, past the edge, with nothing to say whose
 * it was. Same rule as the iPhone's `PaneStrip.arrange`.
 */
export function arrangePanes(panes: PaneInfo[], own: string) {
	const me = panes.find((p) => p.surface === own)
	const rest = panes.filter((p) => p.surface !== own)
	const mine = rest.filter((p) => sameProject(p, me))
	return {
		mine: [...mine.filter(isBacklog), ...mine.filter((p) => !isBacklog(p))],
		others: rest.filter((p) => !sameProject(p, me)),
		/** Another project's backlog is named for it, or it reads as everybody's. */
		name: (p: PaneInfo) =>
			isBacklog(p) && p.dir && me?.dir && !sameProject(p, me) ? `Backlog · ${p.dir.split('/').filter(Boolean).pop()}` : p.title,
	}
}

/**
 * Taps on the drawn screen, as terminal cells — so a TUI in another pane can be
 * clicked from a phone (src/terminal/cmux/index.ts `click`).
 *
 * A TAP, decided on release: the finger moved less than a few pixels and lifted
 * quickly. Anything else was a scroll or a selection and is left to the browser —
 * nothing here cancels an event, so the screen still scrolls and text still selects.
 * The same shape as `tapList` in dom.ts, for the same reason.
 */
export function onCellTap(pre: HTMLElement, hit: (x: number, y: number) => void) {
	let start: { x: number; y: number; at: number } | null = null
	pre.addEventListener('pointerdown', (e) => {
		start = e.isPrimary ? { x: e.clientX, y: e.clientY, at: Date.now() } : null
	})
	pre.addEventListener('pointerup', (e) => {
		const s = start
		start = null
		if (!s || !e.isPrimary) return
		if (Math.hypot(e.clientX - s.x, e.clientY - s.y) > 8 || Date.now() - s.at > 600) return
		// Not if the tap finished a text selection.
		if (String(getSelection() ?? '').length) return
		// Not on a picture or a link: that tap opens it, and must not also click the pane.
		if ((e.target as Element | null)?.closest?.('a, img')) return
		hit(e.clientX, e.clientY)
	})
	pre.addEventListener('pointercancel', () => (start = null))
}

/** The chips, or null when the tab has only the one pane and there is nothing to pick. */
export function paneStrip(panes: PaneInfo[] | undefined, own: string | undefined, pick: (surface: string | null) => void) {
	if (!panes || panes.length < 2 || !own) return null
	const strip = document.createElement('div')
	strip.id = 'panestrip'
	strip.className = 'flex shrink-0 items-center gap-2 overflow-x-auto border-b border-line bg-panel px-3 py-1.5'
	const hint = document.createElement('span')
	hint.className = 'shrink-0 text-[0.72rem] text-faint'
	const chips: [HTMLButtonElement, string | null][] = []
	// The chat first and named as such: it is what the panel is for, and its own title
	// is usually the conversation's subject, which says nothing about being the chat. Its
	// own project's panes share its outlined group, so the connection is drawn.
	const { mine, others, name } = arrangePanes(panes, own)
	const group = document.createElement('div')
	group.className = 'flex shrink-0 items-center gap-1 rounded border border-gold/50 bg-gold/10 p-0.5'
	group.title = 'This session and the panes that belong to it'
	const paint = (on: string | null) => {
		for (const [b, s] of chips) {
			const active = s === on
			b.setAttribute('aria-pressed', String(active))
			b.className = `min-h-9 max-w-[12rem] shrink-0 cursor-pointer truncate rounded border bg-transparent px-3 text-[0.78rem] ${active ? 'border-gold text-gold' : 'border-line text-muted'}`
		}
		hint.textContent = on ? 'tap to click it · messages still go to the chat' : ''
	}
	const chip = (label: string, tip: string, value: string | null, into: HTMLElement) => {
		const b = document.createElement('button')
		b.type = 'button'
		b.textContent = label
		b.title = tip
		chips.push([b, value])
		tap(b, () => {
			paint(value)
			pick(value)
		})
		into.append(b)
	}
	chip('Chat', 'The session itself', null, group)
	for (const p of mine) chip(isBacklog(p) ? 'Backlog' : p.title, `${p.title} — this session's project, view only`, p.surface, group)
	strip.append(group)
	for (const p of others) chip(name(p), `${p.title} — another pane in this tab, view only`, p.surface, strip)
	strip.append(hint)
	paint(null)
	return strip
}
