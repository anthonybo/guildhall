/**
 * System usage (B-37): how busy this computer's processor is, how much memory is in
 * use and how full its disks are, in its own small floating window. Part of the
 * on-demand desk.js bundle.
 *
 * Asked for every 2 s while its window is open and the page is visible, and not at
 * all otherwise; the server reads nothing between asks (src/desktop/usage.ts). The
 * last three minutes are kept here, in the page, for the two graphs.
 *
 * One hue for every mark: nothing here is told apart by color, each graph and meter
 * is labeled in words. Red is kept for "high", and always comes with the word.
 */
import { token } from './controlkey.ts'
import { type FloatWin, floatWin, passwordForm } from './floatwin.ts'

type Reading = {
	cpu: number
	cores: number[]
	mem: { used: number; total: number }
	disks: { name: string; used: number; total: number }[]
	load: number | null
	uptime: number
	model: string
}

const EVERY_MS = 2_000
/** Points kept per graph: three minutes at one every 2 s. */
const SLOTS = 90
const HUE = '#6cb6ff'
/** From here up a number is marked "high". */
const HIGH = 90
const SVG = 'http://www.w3.org/2000/svg'

const el = <K extends keyof HTMLElementTagNameMap>(tag: K, cls: string, text?: string) => {
	const e = document.createElement(tag)
	e.className = cls
	if (text !== undefined) e.textContent = text
	return e
}

const gb = (bytes: number) => {
	const g = bytes / 1024 ** 3
	return g >= 1000 ? `${(g / 1024).toFixed(1)} TB` : `${g.toFixed(g < 100 ? 1 : 0)} GB`
}

const since = (sec: number) => {
	const d = Math.floor(sec / 86_400)
	const h = Math.floor((sec % 86_400) / 3_600)
	return d ? `${d} d ${h} h` : h ? `${h} h ${Math.floor((sec % 3_600) / 60)} min` : `${Math.max(1, Math.floor(sec / 60))} min`
}

/** A graph of the last SLOTS percentages on a fixed 0-100 scale, newest at the right.
 *  Pointing at it reads out the value under the pointer. */
function graph(onPoint: (at: { value: number; ago: number } | undefined) => void) {
	const box = el('div', 'relative h-12 overflow-hidden rounded bg-panel')
	const svg = document.createElementNS(SVG, 'svg')
	svg.setAttribute('viewBox', `0 0 ${SLOTS - 1} 100`)
	svg.setAttribute('preserveAspectRatio', 'none')
	svg.setAttribute('aria-hidden', 'true')
	svg.setAttribute('class', 'absolute inset-0 h-full w-full')
	const half = document.createElementNS(SVG, 'line')
	for (const [k, v] of Object.entries({ x1: 0, x2: SLOTS - 1, y1: 50, y2: 50, stroke: 'rgb(255 255 255 / 0.08)', 'vector-effect': 'non-scaling-stroke' }))
		half.setAttribute(k, String(v))
	const area = document.createElementNS(SVG, 'path')
	area.setAttribute('fill', HUE)
	area.setAttribute('fill-opacity', '0.16')
	const line = document.createElementNS(SVG, 'path')
	for (const [k, v] of Object.entries({ fill: 'none', stroke: HUE, 'stroke-width': 2, 'stroke-linejoin': 'round', 'vector-effect': 'non-scaling-stroke' }))
		line.setAttribute(k, String(v))
	svg.append(half, area, line)
	const hair = el('div', 'pointer-events-none absolute inset-y-0 w-px bg-label/60')
	hair.hidden = true
	box.append(svg, hair)

	let shown: number[] = []
	const point = (e: PointerEvent) => {
		const r = box.getBoundingClientRect()
		const slot = Math.round(((e.clientX - r.left) / r.width) * (SLOTS - 1))
		const i = slot - (SLOTS - shown.length)
		if (i < 0 || i >= shown.length) return leave()
		hair.hidden = false
		hair.style.left = `${(slot / (SLOTS - 1)) * 100}%`
		onPoint({ value: shown[i]!, ago: ((shown.length - 1 - i) * EVERY_MS) / 1000 })
	}
	const leave = () => {
		hair.hidden = true
		onPoint(undefined)
	}
	box.addEventListener('pointermove', point)
	box.addEventListener('pointerdown', point)
	box.addEventListener('pointerleave', leave)

	return {
		el: box,
		draw(values: number[]) {
			shown = values
			const from = SLOTS - values.length
			// 2..98, so a line at 0% or 100% is drawn whole instead of half off the edge.
			const d = values.map((v, i) => `${i ? 'L' : 'M'}${from + i},${(98 - Math.max(0, Math.min(100, v)) * 0.96).toFixed(1)}`).join('')
			line.setAttribute('d', d)
			area.setAttribute('d', values.length ? `${d}L${SLOTS - 1},100L${from},100Z` : '')
		},
	}
}

/** A titled block: a name, a big number, a line of detail beside it, then its marks. */
function block(name: string) {
	const wrap = el('section', 'flex flex-col gap-1.5')
	wrap.setAttribute('aria-label', name)
	const head = el('div', 'flex items-baseline gap-2')
	const big = el('span', 'shrink-0 font-bold text-[1.4rem] leading-none whitespace-nowrap text-label tabular-nums', '–')
	const high = el('span', 'shrink-0 rounded border border-hot px-1 text-[0.68rem] whitespace-nowrap text-hot', '▲ high')
	high.hidden = true
	const detail = el('span', 'ml-auto min-w-0 truncate text-right text-[0.72rem] text-faint tabular-nums')
	head.append(el('span', 'w-14 shrink-0 text-[0.72rem] tracking-wide text-muted uppercase', name), big, high, detail)
	wrap.append(head)
	return { wrap, big, high, detail }
}

export function mountUsage(host: HTMLElement, needsPassword: () => void) {
	let timer: ReturnType<typeof setTimeout> | undefined
	let on = false
	let busy = false
	let last: Reading | undefined
	const history = { cpu: [] as number[], mem: [] as number[] }
	/** What a graph is being pointed at, shown in place of the current number. */
	const pointed: { cpu?: { value: number; ago: number }; mem?: { value: number; ago: number } } = {}

	host.className = 'flex min-h-0 flex-1 flex-col gap-4 overflow-auto overscroll-contain p-3 text-[0.8rem]'
	const note = el('p', 'm-0 text-[0.75rem] text-gold')
	note.hidden = true

	const cpu = block('CPU')
	const cpuGraph = graph((at) => {
		pointed.cpu = at
		draw()
	})
	const cores = el('div', 'grid gap-[2px]')
	cpu.wrap.append(cpuGraph.el, cores)

	const mem = block('Memory')
	const memGraph = graph((at) => {
		pointed.mem = at
		draw()
	})
	mem.wrap.append(memGraph.el)

	const disks = el('section', 'flex flex-col gap-2')
	disks.setAttribute('aria-label', 'Disks')
	const foot = el('p', 'm-0 truncate text-[0.7rem] text-faint')
	host.append(note, cpu.wrap, mem.wrap, disks, foot)

	const say = (text: string) => {
		note.textContent = text
		note.hidden = !text
	}
	const ago = (s: number) => (s ? `${s} s ago` : 'now')

	function draw() {
		const r = last
		if (!r) return
		const c = pointed.cpu
		cpu.big.textContent = `${Math.round(c?.value ?? r.cpu)}%`
		cpu.high.hidden = (c?.value ?? r.cpu) < HIGH
		cpu.detail.textContent = c ? ago(c.ago) : `${r.cores.length} threads${r.load == null ? '' : ` · load ${r.load.toFixed(1)}`}`
		cpuGraph.draw(history.cpu)
		// The bars are rebuilt only when the count changes; otherwise only their fills move.
		if (cores.childElementCount !== r.cores.length) {
			// One row across the window up to 32 threads; beyond that, rows of 9px bars.
			cores.style.gridTemplateColumns = r.cores.length <= 32 ? `repeat(${r.cores.length}, 1fr)` : 'repeat(auto-fill, minmax(9px, 1fr))'
			cores.replaceChildren(
				...r.cores.map(() => {
					const track = el('div', 'relative h-6 overflow-hidden rounded-[2px] bg-panel')
					const fill = el('div', 'absolute inset-x-0 bottom-0 rounded-t-[2px]')
					fill.style.background = HUE
					track.append(fill)
					return track
				}),
			)
		}
		r.cores.forEach((v, i) => {
			const track = cores.children[i] as HTMLElement
			;(track.firstElementChild as HTMLElement).style.height = `${Math.max(v, 2)}%`
			track.title = `Thread ${i + 1}: ${Math.round(v)}%`
		})

		const pct = (r.mem.used / r.mem.total) * 100
		const m = pointed.mem
		mem.big.textContent = m ? `${Math.round(m.value)}%` : gb(r.mem.used)
		mem.high.hidden = (m?.value ?? pct) < HIGH
		mem.detail.textContent = m ? ago(m.ago) : `${Math.round(pct)}% of ${gb(r.mem.total)}`
		memGraph.draw(history.mem)

		disks.replaceChildren(
			...r.disks.map((d) => {
				const full = (d.used / d.total) * 100
				const row = el('div', 'flex items-center gap-2')
				row.title = `${d.name} ${gb(d.used)} used of ${gb(d.total)} (${Math.round(full)}%)`
				const track = el('div', 'h-2 min-w-0 flex-1 overflow-hidden rounded-full bg-panel')
				const fill = el('div', 'h-full rounded-full')
				fill.style.cssText = `width:${Math.max(full, 1)}%;background:${HUE}`
				track.append(fill)
				const free = el('span', 'shrink-0 text-right text-[0.72rem] text-faint tabular-nums', `${gb(d.total - d.used)} free`)
				if (full >= HIGH) {
					free.textContent = `▲ ${free.textContent}`
					free.className = free.className.replace('text-faint', 'text-hot')
				}
				row.append(el('span', 'w-14 shrink-0 truncate font-mono text-[0.72rem] text-muted', r.disks.length > 1 || d.name !== '/' ? `Disk ${d.name}` : 'Disk'), track, free)
				return row
			}),
		)
		foot.textContent = `Up ${since(r.uptime)}${r.model ? ` · ${r.model}` : ''}`
		foot.title = r.model
	}

	async function refresh() {
		// One loop: a tab coming back mid-request must not start a second.
		if (busy) return
		clearTimeout(timer)
		timer = undefined
		if (!on || document.hidden) return
		busy = true
		const res = await fetch('/api/desktop/usage', { headers: { 'x-guildhall-control': token() }, signal: AbortSignal.timeout(10_000) })
			.catch(() => undefined)
			.finally(() => (busy = false))
		if (!on) return
		if (res?.status === 401) return needsPassword()
		if (res?.ok) {
			last = (await res.json()) as Reading
			for (const [k, v] of [['cpu', last.cpu], ['mem', (last.mem.used / last.mem.total) * 100]] as const) {
				history[k].push(v)
				if (history[k].length > SLOTS) history[k].shift()
			}
			say('')
			draw()
		} else {
			say(((await res?.json().catch(() => ({}))) as { error?: string } | undefined)?.error ?? 'Could not reach guildhall.')
		}
		if (on) timer = setTimeout(refresh, EVERY_MS)
	}

	document.addEventListener('visibilitychange', () => {
		if (on && !document.hidden && !timer) void refresh()
	})

	return {
		start() {
			on = true
			// A graph with a gap in it would draw the closed minutes as one straight line.
			history.cpu.length = history.mem.length = 0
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
let view: ReturnType<typeof mountUsage> | undefined
let open = false

/** Opens or closes the usage window; the buttons follow. Top left to start with, so
 *  it does not open on top of the process list (bottom left) or the desktop (right). */
export function toggleUsage(want = !open) {
	open = want
	if (want && !win) {
		const w = floatWin({ key: 'guildhall.usage.place', label: 'Usage', w: 300, h: 350, corner: 'top', onClose: () => toggleUsage(false) })
		win = w
		const host = document.createElement('div')
		w.body.append(host)
		view = mountUsage(host, () => {
			view?.stop()
			host.hidden = true
			passwordForm(w.body, 'System usage', () => {
				host.hidden = false
				view?.start()
			})
		})
	}
	if (!win || !view) return
	win.el.hidden = !want
	want ? view.start() : view.stop()
	for (const b of document.querySelectorAll('#usagebtn, [data-usage]')) b.setAttribute('aria-expanded', String(want))
}
