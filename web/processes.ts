/**
 * The process list (B-34): this computer's programs, busiest first, with a way to end
 * one that is stuck, in its own small floating window. Part of the on-demand desk.js
 * bundle.
 *
 * Refreshed every 3 s while its window is open and the page is visible, and not at
 * all otherwise. Ending asks once, by name, and the server re-checks that the pid is
 * still that program before it acts.
 */
import { token } from './controlkey.ts'
import { type FloatWin, floatWin, passwordForm } from './floatwin.ts'

type Proc = { pid: number; name: string; title: string | null; mb: number; cpu: number | null; locked: string | null }

const EVERY_MS = 3_000

export function mountProcs(host: HTMLElement, needsPassword: () => void) {
	let timer: ReturnType<typeof setTimeout> | undefined
	let on = false
	let procs: Proc[] = []
	/** The row asking "End it?", kept across refreshes so a redraw does not cancel it. */
	let asking: number | undefined

	host.className = 'flex min-h-0 flex-1 flex-col text-[0.8rem]'
	const top = document.createElement('div')
	top.className = 'flex items-center gap-2 border-b border-line p-2'
	const find = document.createElement('input')
	find.type = 'search'
	find.placeholder = 'Filter by name or window'
	find.className = 'min-h-8 min-w-0 flex-1 rounded border border-line bg-bg px-2 text-[16px] text-label min-[560px]:text-[0.8rem]'
	find.addEventListener('input', draw)
	top.append(find)
	const note = document.createElement('p')
	note.className = 'm-0 px-2 py-1 text-[0.75rem] text-gold'
	note.hidden = true
	const list = document.createElement('div')
	list.className = 'min-h-0 flex-1 overflow-auto overscroll-contain'
	host.append(top, note, list)

	const say = (text: string) => {
		note.textContent = text
		note.hidden = !text
	}

	function draw() {
		const q = find.value.trim().toLowerCase()
		const shown = procs
			.filter((p) => !q || p.name.toLowerCase().includes(q) || (p.title ?? '').toLowerCase().includes(q))
			.sort((a, b) => (b.cpu ?? -1) - (a.cpu ?? -1) || b.mb - a.mb)
		list.replaceChildren(...shown.map(row))
		if (!shown.length) {
			const empty = document.createElement('p')
			empty.className = 'm-0 p-3 text-faint'
			// Not "Loading…" under an error that says it will not load.
			empty.textContent = procs.length ? 'Nothing matches.' : note.hidden ? 'Loading…' : ''
			list.append(empty)
		}
	}

	function row(p: Proc) {
		const r = document.createElement('div')
		r.className = 'flex items-center gap-2 border-b border-line/50 px-2 py-1.5'
		const what = document.createElement('div')
		what.className = 'min-w-0 flex-1'
		const name = document.createElement('div')
		name.className = 'truncate text-label'
		name.textContent = p.name
		what.append(name)
		if (p.title) {
			const t = document.createElement('div')
			t.className = 'truncate text-[0.72rem] text-faint'
			t.textContent = p.title
			what.append(t)
		}
		const nums = document.createElement('div')
		nums.className = 'shrink-0 text-right font-mono text-[0.72rem] text-muted tabular-nums'
		nums.textContent = `${p.cpu == null ? '–' : `${p.cpu.toFixed(p.cpu < 10 ? 1 : 0)}%`} · ${p.mb >= 1024 ? `${(p.mb / 1024).toFixed(1)} GB` : `${p.mb} MB`}`
		r.append(what, nums)
		if (asking === p.pid) {
			const yes = button(`End ${p.name}`, 'border-hot bg-hot font-bold text-bg')
			yes.addEventListener('click', () => void end(p))
			const no = button('Cancel', 'border-line text-muted')
			no.addEventListener('click', () => {
				asking = undefined
				draw()
			})
			r.append(yes, no)
		} else {
			const end = button('End', p.locked ? 'border-line text-faint opacity-50' : 'border-hot/60 text-hot hover:bg-hot hover:text-bg')
			end.disabled = !!p.locked
			end.title = p.locked ?? `End ${p.name} (pid ${p.pid}) — it gets no chance to save`
			end.addEventListener('click', () => {
				asking = p.pid
				draw()
			})
			r.append(end)
		}
		return r
	}

	const button = (label: string, look: string) => {
		const b = document.createElement('button')
		b.type = 'button'
		b.textContent = label
		b.className = `min-h-8 shrink-0 cursor-pointer rounded border px-2 text-[0.75rem] disabled:cursor-default ${look}`
		return b
	}

	async function end(p: Proc) {
		asking = undefined
		say(`Ending ${p.name}…`)
		const res = await fetch('/api/desktop/kill', {
			method: 'POST',
			headers: { 'x-guildhall-control': token(), 'content-type': 'application/json' },
			body: JSON.stringify({ pid: p.pid, name: p.name }),
			signal: AbortSignal.timeout(15_000),
		}).catch(() => undefined)
		const body = ((await res?.json().catch(() => ({}))) ?? {}) as { error?: string }
		if (res?.status === 401) return needsPassword()
		say(res?.ok ? `Ended ${p.name}.` : `Could not end ${p.name}: ${body.error ?? 'guildhall did not answer'}`)
		void refresh()
	}

	let busy = false
	async function refresh() {
		// One loop: a tab coming back or an End landing mid-request must not start a second.
		if (busy) return
		clearTimeout(timer)
		timer = undefined
		if (!on || document.hidden) return
		busy = true
		const res = await fetch('/api/desktop/procs', { headers: { 'x-guildhall-control': token() }, signal: AbortSignal.timeout(10_000) })
			.catch(() => undefined)
			.finally(() => (busy = false))
		if (!on) return
		if (res?.status === 401) return needsPassword()
		if (res?.ok) {
			procs = ((await res.json()) as { procs: Proc[] }).procs
			draw()
		} else {
			say(((await res?.json().catch(() => ({}))) as { error?: string } | undefined)?.error ?? 'Could not reach guildhall.')
			draw()
		}
		if (on) timer = setTimeout(refresh, EVERY_MS)
	}

	document.addEventListener('visibilitychange', () => {
		if (on && !document.hidden && !timer) void refresh()
	})

	return {
		start() {
			on = true
			draw()
			void refresh()
		},
		stop() {
			on = false
			clearTimeout(timer)
			timer = undefined
		},
	}
}

let win: FloatWin | undefined
let list: ReturnType<typeof mountProcs> | undefined
let open = false

/** Opens or closes the process list's own small window; the buttons follow. Narrow
 *  and short to start with, the owner's ask: a corner of the screen, not most of it. */
export function toggleProcs(want = !open) {
	open = want
	if (want && !win) {
		const w = floatWin({ key: 'guildhall.procs.place', label: 'Processes', w: 300, h: 360, corner: 'left', onClose: () => toggleProcs(false) })
		win = w
		const host = document.createElement('div')
		w.body.append(host)
		list = mountProcs(host, () => {
			list?.stop()
			host.hidden = true
			passwordForm(w.body, 'The process list', () => {
				host.hidden = false
				list?.start()
			})
		})
	}
	if (!win || !list) return
	win.el.hidden = !want
	want ? list.start() : list.stop()
	for (const b of document.querySelectorAll('#procbtn, [data-procs]')) b.setAttribute('aria-expanded', String(want))
}
