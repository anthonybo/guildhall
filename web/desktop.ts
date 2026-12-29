/**
 * The desktop view (B-07): a small floating window showing this computer's screen,
 * which can be dragged, resized, switched between screens and made full screen.
 * View-only.
 *
 * Costs nothing until it is opened, and stops the moment it is closed or the tab is
 * hidden; the server stops its capture helper shortly after (desktop/feed.ts). The
 * pictures come as one film (film.ts), which lowers itself on a line that cannot carry it.
 */
import { token } from './controlkey.ts'
import { Film } from './film.ts'
import { type FloatWin, floatWin, iconButton, passwordForm } from './floatwin.ts'

const SCREEN = 'guildhall.desktop.screen'
/** The server makes pictures in steps of this many pixels (stepWidth in desktop/feed.ts);
 *  asking in the same steps keeps a window being resized from asking anew for every pixel. */
const STEP = 160

let win: FloatWin | undefined
let picture: HTMLCanvasElement
let film: Film
let note: HTMLElement
let pick: HTMLSelectElement
let screenNo = Number(localStorage.getItem(SCREEN) ?? 'NaN')
let running = false

const full = () => !!win && (document.fullscreenElement === win.el || win.el.classList.contains('dt-max'))

function say(text: string) {
	note.textContent = text
	note.hidden = !text
}

/** The film's address for the picture as it is on the page now. */
function url(part: number, fps: number) {
	const width = (full() ? screen.width : (win?.place.w ?? 360)) * (devicePixelRatio || 1) * part
	return `/api/desktop/stream?screen=${Number.isFinite(screenNo) ? screenNo : 0}&w=${Math.ceil(width / STEP) * STEP}&fps=${fps}`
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
	}
	pick.value = String(screenNo)
}

function start() {
	running = true
	// The list first, so the first picture is of the right screen rather than screen 0.
	void screens().finally(() => running && film.start())
}

function stop() {
	running = false
	film.stop()
}

function build() {
	const w = floatWin({ key: 'guildhall.desktop.place', label: 'Desktop', w: 360, corner: 'right', onClose: () => toggleDesktop(false), frozen: full })
	win = w
	w.el.classList.add('[&.dt-max]:!inset-0', '[&.dt-max]:!w-auto', '[&.dt-max]:!h-auto', '[&.dt-max]:rounded-none', '[&.dt-max>div:last-child]:hidden')
	pick = document.createElement('select')
	pick.hidden = true
	pick.className = 'min-h-7 max-w-[11rem] rounded border border-line bg-bg px-1 text-[0.75rem] text-label'
	pick.addEventListener('change', () => {
		picture.hidden = true // a different shape: re-fit once the new picture lands
		screenNo = Number(pick.value)
		localStorage.setItem(SCREEN, pick.value)
		film.again()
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
	})
	w.bar.lastElementChild!.before(pick, max)
	w.body.classList.add('min-h-24', 'bg-black')
	picture = document.createElement('canvas')
	picture.setAttribute('role', 'img')
	picture.setAttribute('aria-label', 'This computer’s screen')
	// Hidden until there is a picture: an empty canvas is a black box of the wrong shape.
	picture.hidden = true
	picture.className = 'block h-auto w-full [.dt-max_&]:h-full [.dt-max_&]:object-contain'
	picture.addEventListener('dblclick', () => max.click())
	note = document.createElement('p')
	note.className = 'absolute inset-x-0 top-0 m-0 bg-bg/85 px-2 py-1 text-[0.75rem] text-gold'
	note.hidden = true
	w.body.append(picture, note)
	film = new Film({
		canvas: picture,
		url,
		headers: () => ({ 'x-guildhall-control': token() }),
		say,
		refused: () => {
			stop()
			say('')
			passwordForm(w.body, 'The desktop', start)
		},
		drawn: () => {
			if (!picture.hidden) return
			picture.hidden = false
			// The first picture gives the window its height; keep it inside the page.
			w.fit()
		},
	})
	document.addEventListener('fullscreenchange', () => {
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
