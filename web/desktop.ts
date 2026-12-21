/**
 * The desktop view (B-07): a small floating window showing this computer's screen,
 * which can be dragged, resized, switched between screens and made full screen.
 * View-only.
 *
 * Costs nothing until it is opened, and stops asking the moment it is closed or the
 * tab is hidden; the server stops its capture helper shortly after (desktop/feed.ts).
 * The next picture is fetched only once the last one has arrived, so a slow phone
 * gets fewer pictures rather than a queue of them.
 */
import { KEY, token } from './controlkey.ts'
import { mountProcs } from './processes.ts'

const PLACE = 'guildhall.desktop'
/** Between pictures, from the arrival of one to the request for the next: about two a
 *  second in the corner, three full screen. The server caps it again (MIN_GAP_MS). */
const GAP_MS = 500
const GAP_FULL_MS = 300
/** A still screen is asked less and less often, up to this. Every ask costs the PC a
 *  screen read (~12 cpu-ms for one screen at 640px, measured, nearly all of it the
 *  scale-copy) even when the answer is "unchanged", so a desktop nobody is touching
 *  drops from 2 reads a second to one every 2 s. The first change snaps it back. */
const GAP_STILL_MAX_MS = 2_000

type Place = { x: number; y: number; w: number; screen: number }

let el: HTMLElement | undefined
let img: HTMLImageElement
let note: HTMLElement
let pick: HTMLSelectElement
let place: Place
let tag = ''
let timer: ReturnType<typeof setTimeout> | undefined
let running = false
let busy = false
/** The Processes tab is showing instead of the picture. */
let listing = false
let stopList = () => {}
/** How many answers in a row were "unchanged". */
let still = 0
let url = ''

const load = (): Place => {
	try {
		const p = JSON.parse(localStorage.getItem(PLACE) ?? '')
		if (typeof p?.w === 'number') return p
	} catch {}
	const w = Math.min(420, innerWidth - 24)
	return { x: innerWidth - w - 12, y: innerHeight - w * 0.6 - 60, w, screen: 0 }
}
const save = () => localStorage.setItem(PLACE, JSON.stringify(place))
const full = () => !!el && (document.fullscreenElement === el || el.classList.contains('dt-max'))

/** Kept on screen: a window dragged half off, or remembered from a wider display,
 *  must never be unreachable. */
function fit() {
	if (!el) return
	place.w = Math.max(200, Math.min(place.w, innerWidth - 8))
	place.x = Math.max(4 - place.w + 80, Math.min(place.x, innerWidth - 80))
	place.y = Math.max(4, Math.min(place.y, innerHeight - 40))
	Object.assign(el.style, { left: `${place.x}px`, top: `${place.y}px`, width: `${place.w}px` })
}

function say(text: string) {
	note.textContent = text
	note.hidden = !text
}

async function tick() {
	timer = undefined
	// One loop, ever: a screen switch or a tab coming back while a picture is on its
	// way would otherwise start a second one beside it.
	if (!running || document.hidden || busy || listing) return
	busy = true
	await fetchOne().finally(() => (busy = false))
	const base = full() ? GAP_FULL_MS : GAP_MS
	if (running && !timer) timer = setTimeout(tick, Math.min(GAP_STILL_MAX_MS, base * 2 ** still))
}

async function fetchOne() {
	const width = Math.round((full() ? screen.width : place.w) * (devicePixelRatio || 1))
	try {
		const res = await fetch(`/api/desktop/frame?screen=${place.screen}&w=${width}`, {
			headers: { 'x-guildhall-control': token(), 'if-none-match': tag },
			signal: AbortSignal.timeout(10_000),
		})
		if (!running) return
		still = res.status === 304 ? Math.min(still + 1, 4) : 0
		if (res.status === 200) {
			tag = res.headers.get('etag') ?? ''
			const next = URL.createObjectURL(await res.blob())
			img.src = next
			if (url) URL.revokeObjectURL(url)
			url = next
			say('')
		} else if (res.status === 401) {
			// Stop on a refusal, as the terminal does (termpass.ts): retrying a wrong
			// password on a timer is how a device locks itself out.
			return unlock()
		} else if (res.status !== 304) {
			const why = ((await res.json().catch(() => ({}))) as { error?: string }).error ?? `error ${res.status}`
			say(why === 'locked' ? 'The screen is locked, or an admin prompt is up.' : why)
		}
	} catch {
		say('Could not reach guildhall.')
	}
}

function unlock() {
	stop()
	say('')
	const form = document.createElement('form')
	form.className = 'flex flex-col gap-2 bg-bg p-3 text-[0.8rem] text-muted'
	form.innerHTML = '<span>The desktop needs the control password, as a terminal does.</span><input type="password" autocomplete="off" class="min-h-10 rounded border border-line bg-bg px-2 font-mono text-[16px] text-label" placeholder="control password"><button class="cursor-pointer rounded border border-gold bg-gold px-3 py-1 font-bold text-bg">Unlock</button>'
	form.addEventListener('submit', (e) => {
		e.preventDefault()
		sessionStorage.setItem(KEY, (form.querySelector('input') as HTMLInputElement).value.trim())
		form.remove()
		start()
	})
	el?.querySelector('.dt-body')?.append(form)
	form.querySelector('input')?.focus()
}

async function screens() {
	const res = await fetch('/api/desktop/screens', { headers: { 'x-guildhall-control': token() }, signal: AbortSignal.timeout(15_000) }).catch(() => undefined)
	if (!res?.ok) return
	const list = ((await res.json()) as { screens: { i: number; w: number; h: number; primary: boolean }[] }).screens
	const opts = list.map((s) => new Option(`Screen ${s.i + 1}${s.primary ? ' (main)' : ''} · ${s.w}×${s.h}`, String(s.i)))
	if (list.length > 1) opts.push(new Option('All screens', '-1'))
	pick.replaceChildren(...opts)
	pick.hidden = list.length < 2
	// The main screen when nothing was chosen yet: Windows numbers screens in its own
	// order, and on the PC screen 0 is not the main one (measured: it is 2).
	if (!localStorage.getItem(PLACE) || !opts.some((o) => o.value === String(place.screen))) {
		place.screen = list.find((s) => s.primary)?.i ?? 0
		tag = ''
	}
	pick.value = String(place.screen)
}

function start() {
	running = true
	clearTimeout(timer)
	// The list first, so the first picture is of the right screen rather than screen 0.
	void screens().finally(() => void tick())
}

function stop() {
	running = false
	clearTimeout(timer)
	timer = undefined
}

/** Dragging by the title bar, and resizing from the corner, with one pointer handler. */
function drag(handle: HTMLElement, move: (dx: number, dy: number, from: Place) => void) {
	handle.addEventListener('pointerdown', (e) => {
		if ((e.target as HTMLElement).closest('button,select') || full()) return
		e.preventDefault()
		handle.setPointerCapture(e.pointerId)
		const from = { ...place }
		const x0 = e.clientX
		const y0 = e.clientY
		const go = (m: PointerEvent) => {
			move(m.clientX - x0, m.clientY - y0, from)
			fit()
		}
		const end = () => {
			handle.removeEventListener('pointermove', go)
			save()
		}
		handle.addEventListener('pointermove', go)
		handle.addEventListener('pointerup', end, { once: true })
		handle.addEventListener('pointercancel', end, { once: true })
	})
}

const button = (label: string, title: string) => {
	const b = document.createElement('button')
	b.type = 'button'
	b.textContent = label
	b.title = title
	b.setAttribute('aria-label', title)
	b.className = 'inline-flex min-h-8 min-w-8 cursor-pointer items-center justify-center rounded text-muted hover:text-gold focus-visible:outline-2 focus-visible:outline-gold'
	return b
}

function build() {
	place = load()
	el = document.createElement('section')
	el.setAttribute('aria-label', 'Desktop')
	el.className = 'fixed z-[30] flex flex-col overflow-hidden rounded-md border border-line bg-bg shadow-[0_8px_30px_rgb(0_0_0/0.5)] [&.dt-max]:!inset-0 [&.dt-max]:!w-auto [&.dt-max]:rounded-none'
	const bar = document.createElement('div')
	bar.className = 'flex cursor-move touch-none items-center gap-1 border-b border-line px-2 text-[0.78rem] text-muted select-none'
	const name = document.createElement('span')
	name.className = 'mr-auto text-faint'
	name.textContent = 'Desktop'
	pick = document.createElement('select')
	pick.hidden = true
	pick.className = 'min-h-7 max-w-[11rem] rounded border border-line bg-bg px-1 text-[0.75rem] text-label'
	pick.addEventListener('change', () => {
		place.screen = Number(pick.value)
		tag = ''
		save()
		clearTimeout(timer)
		void tick()
	})
	const max = button('⤢', 'Full screen')
	max.addEventListener('click', () => {
		if (full()) {
			if (document.fullscreenElement) void document.exitFullscreen()
			el?.classList.remove('dt-max')
		} else {
			// The class fills the window everywhere; real full screen on top where the
			// browser has it (not the iPhone, which only does it for video).
			el?.classList.add('dt-max')
			if (el?.requestFullscreen) void el.requestFullscreen().catch(() => {})
		}
		tag = '' // a different size: the next picture must come, not a 304
	})
	// The process list (processes.ts) in the same window, so a frozen game can be seen
	// and ended without leaving it. While the list shows, no pictures are taken.
	const tab = button('Processes', 'Show the programs running on this computer')
	tab.classList.add('px-1.5', 'border', 'border-line')
	const list = document.createElement('div')
	list.hidden = true
	const procs = mountProcs(list, () => {
		showList(false)
		unlock()
	})
	const showList = (on: boolean) => {
		listing = on
		tab.textContent = on ? 'Screen' : 'Processes'
		tab.title = on ? 'Back to the screen' : 'Show the programs running on this computer'
		list.hidden = !on
		body.hidden = on
		pick.classList.toggle('invisible', on)
		if (on) {
			clearTimeout(timer)
			timer = undefined
			procs.start()
		} else {
			procs.stop()
			tag = '' // the picture is stale by now: ask for a full one
			if (running) void tick()
		}
	}
	tab.addEventListener('click', () => showList(!listing))
	stopList = () => {
		procs.stop()
		if (listing) showList(false)
	}
	const x = button('✕', 'Close the desktop view')
	x.addEventListener('click', () => toggleDesktop(false))
	bar.append(name, tab, pick, max, x)
	const body = document.createElement('div')
	body.className = 'dt-body relative min-h-24 bg-black [.dt-max_&]:min-h-0 [.dt-max_&]:flex-1'
	img = document.createElement('img')
	// Hidden until there is a picture: an empty <img> draws its alt text under the note.
	img.alt = 'This computer’s screen'
	img.hidden = true
	img.addEventListener('load', () => (img.hidden = false))
	img.className = 'block h-auto w-full [.dt-max_&]:h-full [.dt-max_&]:object-contain'
	img.addEventListener('dblclick', () => max.click())
	note = document.createElement('p')
	note.className = 'absolute inset-x-0 top-0 m-0 bg-bg/85 px-2 py-1 text-[0.75rem] text-gold'
	note.hidden = true
	body.append(img, note)
	const grip = document.createElement('div')
	grip.className = 'absolute right-0 bottom-0 h-5 w-5 cursor-nwse-resize touch-none [.dt-max_&]:hidden'
	grip.style.background = 'linear-gradient(135deg, transparent 50%, rgb(255 255 255 / 0.25) 50%)'
	el.append(bar, body, list, grip)
	drag(bar, (dx, dy, from) => {
		place.x = from.x + dx
		place.y = from.y + dy
	})
	drag(grip, (dx, _dy, from) => {
		place.w = from.w + dx
	})
	document.body.append(el)
	fit()
	addEventListener('resize', fit)
	document.addEventListener('visibilitychange', () => {
		if (running && !document.hidden && !timer) void tick()
	})
	document.addEventListener('fullscreenchange', () => {
		tag = ''
		// Esc out of real full screen leaves the window, not a page-sized one.
		if (!document.fullscreenElement) el?.classList.remove('dt-max')
	})
}

export const desktopOpen = () => running

/** Opens or closes the view; the button's aria-expanded follows. */
export function toggleDesktop(open = !running) {
	if (open) {
		if (!el) build()
		el!.hidden = false
		start()
	} else if (el) {
		stop()
		stopList()
		if (document.fullscreenElement) void document.exitFullscreen()
		el.classList.remove('dt-max')
		el.hidden = true
	}
	for (const b of document.querySelectorAll('#deskbtn, [data-desk]')) b.setAttribute('aria-expanded', String(open))
}
