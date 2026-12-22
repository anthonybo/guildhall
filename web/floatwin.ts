/**
 * A small floating window: dragged by its title bar, resized from its corner, kept on
 * screen, and put back where it was left. The desktop view and the process list each
 * open one (desk.ts), so both move and size the same way.
 */
import { KEY } from './controlkey.ts'

export type Place = { x: number; y: number; w: number; h?: number }

export type FloatWin = {
	el: HTMLElement
	bar: HTMLElement
	body: HTMLElement
	place: Place
	save: () => void
	fit: () => void
}

type Opts = {
	/** localStorage key for where it was left. */
	key: string
	label: string
	/** The size it first opens at. Give `h` for a window whose height is resized too;
	 *  without it the content sets the height (the desktop picture keeps its shape). */
	w: number
	h?: number
	/** Which corner it first appears near, so two windows do not open on top of each
	 *  other: bottom left, bottom right, or `top` (top left). */
	corner: 'left' | 'right' | 'top'
	onClose: () => void
	/** True while something (full screen) should freeze dragging. */
	frozen?: () => boolean
	/** After the size is reset, so a picture can be re-fetched at the new width. */
	onReset?: () => void
}

export const iconButton = (label: string, title: string) => {
	const b = document.createElement('button')
	b.type = 'button'
	b.textContent = label
	b.title = title
	b.setAttribute('aria-label', title)
	b.className = 'inline-flex min-h-8 min-w-8 cursor-pointer items-center justify-center rounded text-muted hover:text-gold focus-visible:outline-2 focus-visible:outline-gold'
	return b
}

export function floatWin(o: Opts): FloatWin {
	const load = (): Place => {
		try {
			const p = JSON.parse(localStorage.getItem(o.key) ?? '')
			if (typeof p?.w === 'number') return p
		} catch {}
		const w = Math.min(o.w, innerWidth - 24)
		const h = o.h === undefined ? undefined : Math.min(o.h, innerHeight - 120)
		return { x: o.corner === 'right' ? innerWidth - w - 12 : 12, y: o.corner === 'top' ? 60 : Math.max(60, innerHeight - (h ?? w * 0.6) - 60), w, h }
	}
	const place = load()
	const el = document.createElement('section')
	el.setAttribute('aria-label', o.label)
	el.className = 'fixed z-[30] flex flex-col overflow-hidden rounded-md border border-line bg-bg shadow-[0_8px_30px_rgb(0_0_0/0.5)]'
	const bar = document.createElement('div')
	bar.className = 'flex shrink-0 cursor-move touch-none items-center gap-1 border-b border-line px-2 text-[0.78rem] text-muted select-none'
	const name = document.createElement('span')
	name.className = 'mr-auto truncate text-faint'
	name.textContent = o.label
	const back = iconButton('↺', 'Reset its size and place (or double-click the title)')
	back.addEventListener('click', () => reset())
	bar.addEventListener('dblclick', (e) => {
		if (!(e.target as HTMLElement).closest('button,select,input')) reset()
	})
	const x = iconButton('✕', `Close ${o.label.toLowerCase()}`)
	x.addEventListener('click', o.onClose)
	bar.append(name, back, x)
	const body = document.createElement('div')
	body.className = 'relative flex min-h-0 flex-1 flex-col'
	const grip = document.createElement('div')
	grip.className = 'absolute right-0 bottom-0 z-[1] h-5 w-5 cursor-nwse-resize touch-none'
	grip.style.background = 'linear-gradient(135deg, transparent 50%, rgb(255 255 255 / 0.25) 50%)'
	el.append(bar, body, grip)

	/** Kept on screen: a window dragged half off, or remembered from a wider display,
	 *  must never be unreachable. */
	const apply = () =>
		Object.assign(el.style, { left: `${place.x}px`, top: `${place.y}px`, width: `${place.w}px`, height: place.h === undefined ? '' : `${place.h}px` })
	const fit = () => {
		place.w = Math.max(200, Math.min(place.w, innerWidth - 8))
		if (place.h !== undefined) place.h = Math.max(140, Math.min(place.h, innerHeight - 8))
		place.x = Math.max(4 - place.w + 80, Math.min(place.x, innerWidth - 80))
		place.y = Math.max(4, Math.min(place.y, innerHeight - 40))
		apply()
		// The whole window stays inside the page, its resize corner included: the
		// desktop's height follows the screen's shape, so widening it used to push the
		// bottom (and the corner) out of reach, with no way back. Up first, then smaller.
		const r = el.getBoundingClientRect()
		if (el.hidden || r.height === 0 || r.bottom <= innerHeight - 4) return
		place.y = Math.max(4, innerHeight - 4 - r.height)
		if (r.height > innerHeight - 8) {
			if (place.h !== undefined) place.h = innerHeight - 8
			else place.w = Math.max(200, Math.floor(place.w * ((innerHeight - 8) / r.height)))
		}
		apply()
	}
	/** Back to where and how big it first opened. */
	const reset = () => {
		localStorage.removeItem(o.key)
		Object.assign(place, load())
		fit()
		save()
		o.onReset?.()
	}
	const save = () => localStorage.setItem(o.key, JSON.stringify(place))

	const drag = (handle: HTMLElement, move: (dx: number, dy: number, from: Place) => void) =>
		handle.addEventListener('pointerdown', (e) => {
			if ((e.target as HTMLElement).closest('button,select,input') || o.frozen?.()) return
			e.preventDefault()
			handle.setPointerCapture(e.pointerId)
			const from = { ...place }
			let done = false
			const go = (m: PointerEvent) => {
				// No button held means the release was never delivered (let go outside the
				// page, a trackpad gesture): end here. Relying on pointerup alone left the
				// move handler attached, and then merely hovering over the corner resized
				// the window — the owner's report, reproduced with a release the page
				// never saw (360 -> 310 by the drag, then -> 286 by hovering alone).
				if (m.buttons === 0) return end()
				move(m.clientX - e.clientX, m.clientY - e.clientY, from)
				fit()
			}
			const end = () => {
				if (done) return
				done = true
				handle.removeEventListener('pointermove', go)
				save()
			}
			handle.addEventListener('pointermove', go)
			for (const ev of ['pointerup', 'pointercancel', 'lostpointercapture']) handle.addEventListener(ev, end, { once: true })
		})
	drag(bar, (dx, dy, from) => {
		place.x = from.x + dx
		place.y = from.y + dy
	})
	// Never past the page's right or bottom edge, so the corner stays under the pointer
	// (measured: unclamped, a drag to the right grew it to 1196px from x=908, its corner
	// 830px off a 1280px page).
	drag(grip, (dx, dy, from) => {
		place.w = Math.min(from.w + dx, innerWidth - 4 - place.x)
		if (from.h !== undefined) place.h = Math.min(from.h + dy, innerHeight - 4 - place.y)
	})
	document.body.append(el)
	fit()
	addEventListener('resize', fit)
	return { el, bar, body, place, save, fit }
}

/** The control password form, shown in a window when the server refuses the one held. */
export function passwordForm(host: HTMLElement, what: string, done: () => void) {
	const form = document.createElement('form')
	form.className = 'flex flex-col gap-2 bg-bg p-3 text-[0.8rem] text-muted'
	form.innerHTML = `<span>${what} needs the control password, as a terminal does.</span><input type="password" autocomplete="off" class="min-h-10 rounded border border-line bg-bg px-2 font-mono text-[16px] text-label" placeholder="control password"><button class="cursor-pointer rounded border border-gold bg-gold px-3 py-1 font-bold text-bg">Unlock</button>`
	form.addEventListener('submit', (e) => {
		e.preventDefault()
		sessionStorage.setItem(KEY, (form.querySelector('input') as HTMLInputElement).value.trim())
		form.remove()
		done()
	})
	host.append(form)
	form.querySelector('input')?.focus()
}
