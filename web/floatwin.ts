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
	/** Which corner it first appears near, so two windows do not open on top of each other. */
	corner: 'left' | 'right'
	onClose: () => void
	/** True while something (full screen) should freeze dragging. */
	frozen?: () => boolean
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
		return { x: o.corner === 'right' ? innerWidth - w - 12 : 12, y: Math.max(60, innerHeight - (h ?? w * 0.6) - 60), w, h }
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
	const x = iconButton('✕', `Close ${o.label.toLowerCase()}`)
	x.addEventListener('click', o.onClose)
	bar.append(name, x)
	const body = document.createElement('div')
	body.className = 'relative flex min-h-0 flex-1 flex-col'
	const grip = document.createElement('div')
	grip.className = 'absolute right-0 bottom-0 z-[1] h-5 w-5 cursor-nwse-resize touch-none'
	grip.style.background = 'linear-gradient(135deg, transparent 50%, rgb(255 255 255 / 0.25) 50%)'
	el.append(bar, body, grip)

	/** Kept on screen: a window dragged half off, or remembered from a wider display,
	 *  must never be unreachable. */
	const fit = () => {
		place.w = Math.max(200, Math.min(place.w, innerWidth - 8))
		if (place.h !== undefined) place.h = Math.max(140, Math.min(place.h, innerHeight - 8))
		place.x = Math.max(4 - place.w + 80, Math.min(place.x, innerWidth - 80))
		place.y = Math.max(4, Math.min(place.y, innerHeight - 40))
		Object.assign(el.style, { left: `${place.x}px`, top: `${place.y}px`, width: `${place.w}px`, height: place.h === undefined ? '' : `${place.h}px` })
	}
	const save = () => localStorage.setItem(o.key, JSON.stringify(place))

	const drag = (handle: HTMLElement, move: (dx: number, dy: number, from: Place) => void) =>
		handle.addEventListener('pointerdown', (e) => {
			if ((e.target as HTMLElement).closest('button,select,input') || o.frozen?.()) return
			e.preventDefault()
			handle.setPointerCapture(e.pointerId)
			const from = { ...place }
			const go = (m: PointerEvent) => {
				move(m.clientX - e.clientX, m.clientY - e.clientY, from)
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
	drag(bar, (dx, dy, from) => {
		place.x = from.x + dx
		place.y = from.y + dy
	})
	drag(grip, (dx, dy, from) => {
		place.w = from.w + dx
		if (from.h !== undefined) place.h = from.h + dy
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
