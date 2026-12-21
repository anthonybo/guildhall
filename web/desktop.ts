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
import { token } from './controlkey.ts'
import { type FloatWin, floatWin, iconButton, passwordForm } from './floatwin.ts'

const SCREEN = 'guildhall.desktop.screen'
/** Between pictures, from the arrival of one to the request for the next: about two a
 *  second in the corner, three full screen. The server caps it again (MIN_GAP_MS). */
const GAP_MS = 500
const GAP_FULL_MS = 300
/** A still screen is asked less and less often, up to this. Every ask costs the PC a
 *  screen read (~12 cpu-ms for one screen at 640px, measured, nearly all of it the
 *  scale-copy) even when the answer is "unchanged", so a desktop nobody is touching
 *  drops from 2 reads a second to one every 2 s. The first change snaps it back. */
const GAP_STILL_MAX_MS = 2_000

let win: FloatWin | undefined
let img: HTMLImageElement
let note: HTMLElement
let pick: HTMLSelectElement
let screenNo = Number(localStorage.getItem(SCREEN) ?? 'NaN')
let tag = ''
let timer: ReturnType<typeof setTimeout> | undefined
let running = false
let busy = false
/** How many answers in a row were "unchanged". */
let still = 0
let url = ''

const full = () => !!win && (document.fullscreenElement === win.el || win.el.classList.contains('dt-max'))

function say(text: string) {
	note.textContent = text
	note.hidden = !text
}

async function tick() {
	timer = undefined
	// One loop, ever: a screen switch or a tab coming back while a picture is on its
	// way would otherwise start a second one beside it.
	if (!running || document.hidden || busy) return
	busy = true
	await fetchOne().finally(() => (busy = false))
	const base = full() ? GAP_FULL_MS : GAP_MS
	if (running && !timer) timer = setTimeout(tick, Math.min(GAP_STILL_MAX_MS, base * 2 ** still))
}

async function fetchOne() {
	const width = Math.round((full() ? screen.width : (win?.place.w ?? 360)) * (devicePixelRatio || 1))
	try {
		const res = await fetch(`/api/desktop/frame?screen=${Number.isFinite(screenNo) ? screenNo : 0}&w=${width}`, {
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
			stop()
			say('')
			if (win) passwordForm(win.body, 'The desktop', start)
		} else if (res.status !== 304) {
			const why = ((await res.json().catch(() => ({}))) as { error?: string }).error ?? `error ${res.status}`
			say(why === 'locked' ? 'The screen is locked, or an admin prompt is up.' : why)
		}
	} catch {
		say('Could not reach guildhall.')
	}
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
	if (!opts.some((o) => o.value === String(screenNo))) {
		screenNo = list.find((s) => s.primary)?.i ?? 0
		tag = ''
	}
	pick.value = String(screenNo)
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

function build() {
	const w = floatWin({ key: 'guildhall.desktop.place', label: 'Desktop', w: 360, corner: 'right', onClose: () => toggleDesktop(false), frozen: full, onReset: () => (tag = '') })
	win = w
	w.el.classList.add('[&.dt-max]:!inset-0', '[&.dt-max]:!w-auto', '[&.dt-max]:!h-auto', '[&.dt-max]:rounded-none', '[&.dt-max>div:last-child]:hidden')
	pick = document.createElement('select')
	pick.hidden = true
	pick.className = 'min-h-7 max-w-[11rem] rounded border border-line bg-bg px-1 text-[0.75rem] text-label'
	pick.addEventListener('change', () => {
		img.hidden = true // a different shape: re-fit once the new picture lands
		screenNo = Number(pick.value)
		localStorage.setItem(SCREEN, pick.value)
		tag = ''
		clearTimeout(timer)
		void tick()
	})
	const max = iconButton('⤢', 'Full screen')
	max.addEventListener('click', () => {
		if (full()) {
			if (document.fullscreenElement) void document.exitFullscreen()
			w.el.classList.remove('dt-max')
		} else {
			// The class fills the window everywhere; real full screen on top where the
			// browser has it (not the iPhone, which only does it for video).
			w.el.classList.add('dt-max')
			if (w.el.requestFullscreen) void w.el.requestFullscreen().catch(() => {})
		}
		tag = '' // a different size: the next picture must come, not a 304
	})
	w.bar.lastElementChild!.before(pick, max)
	w.body.classList.add('min-h-24', 'bg-black')
	img = document.createElement('img')
	// Hidden until there is a picture: an empty <img> draws its alt text under the note.
	img.alt = 'This computer’s screen'
	img.hidden = true
	img.addEventListener('load', () => {
		const first = img.hidden
		img.hidden = false
		// The first picture gives the window its height; keep it inside the page.
		if (first) w.fit()
	})
	img.className = 'block h-auto w-full [.dt-max_&]:h-full [.dt-max_&]:object-contain'
	img.addEventListener('dblclick', () => max.click())
	note = document.createElement('p')
	note.className = 'absolute inset-x-0 top-0 m-0 bg-bg/85 px-2 py-1 text-[0.75rem] text-gold'
	note.hidden = true
	w.body.append(img, note)
	document.addEventListener('visibilitychange', () => {
		if (running && !document.hidden && !timer) void tick()
	})
	document.addEventListener('fullscreenchange', () => {
		tag = ''
		// Esc out of real full screen leaves the window, not a page-sized one.
		if (!document.fullscreenElement) w.el.classList.remove('dt-max')
	})
}

/** Opens or closes the view; the buttons' aria-expanded follows. */
export function toggleDesktop(open = !running) {
	if (open) {
		if (!win) build()
		win!.el.hidden = false
		start()
	} else if (win) {
		stop()
		if (document.fullscreenElement) void document.exitFullscreen()
		win.el.classList.remove('dt-max')
		win.el.hidden = true
	}
	for (const b of document.querySelectorAll('#deskbtn, [data-desk]')) b.setAttribute('aria-expanded', String(open))
}
