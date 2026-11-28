/**
 * What an opened row in the session list can do besides open a terminal: queue a
 * message for a session with no terminal, and give a session a different character.
 *
 * Out of list.ts because that file is about drawing the list, and it had passed the
 * 500-line limit before the second action arrived.
 */
import type { Session } from '../src/data/types.ts'
import { hasControl, sendTo, setControl } from './terminal.ts'
import { newLook } from './look.ts'

/** The password box both actions show while the grant is not held. */
function passwordBox() {
	// The panel owns the grant and the storage key; this reuses both rather than
	// keeping a second copy of the password.
	const pass = document.createElement('input')
	pass.type = 'password'
	pass.autocomplete = 'off'
	pass.placeholder = 'control password'
	// 16px, like every other input here: below that a phone zooms the page on focus.
	pass.className = 'mb-1.5 min-h-11 w-full rounded border border-line bg-bg px-2.5 py-2 font-mono text-[16px] text-label'
	return pass
}

/** Keys and clicks inside an action belong to it, not to the row that toggles open. */
function keepInside(el: HTMLElement, enter?: () => void) {
	el.addEventListener('click', (e) => e.stopPropagation())
	el.addEventListener('keydown', (e) => {
		e.stopPropagation()
		if (e.key === 'Enter') enter?.()
	})
}

/**
 * A place to type, for a session with no terminal to open.
 *
 * The send path worked before this existed and was reachable only by hand: the message
 * box lives inside the terminal panel, and that panel opens for a cmux pane, which a
 * Codex session is not. So "the browser can type into a Codex session" described an API
 * with no button.
 *
 * Deliberately not a terminal. There is no screen to read and no keys to press — the
 * message is queued for the session's next turn — so this offers exactly what the
 * mechanism does and nothing that looks like more.
 */
export function sendBox(s: Session) {
	const box = document.createElement('div')
	box.className = '[grid-area:detail] mt-2 border-t border-line pt-2'

	const say = document.createElement('p')
	say.className = 'm-0 mb-1.5 text-[0.78rem] text-faint'
	box.append(say)

	const pass = passwordBox()

	const row = document.createElement('div')
	row.className = 'flex gap-1.5'
	const text = document.createElement('input')
	text.type = 'text'
	text.placeholder = 'queue a message'
	text.className = 'min-h-11 min-w-0 flex-1 rounded border border-line bg-bg px-2.5 py-2 text-[16px] text-label'
	const go = document.createElement('button')
	go.type = 'button'
	go.textContent = 'Queue'
	go.className = 'min-h-11 cursor-pointer rounded border border-gold bg-gold px-3 font-bold text-bg disabled:cursor-default disabled:opacity-50'
	row.append(text, go)

	const draw = () => {
		const locked = !hasControl()
		pass.hidden = !locked
		say.textContent = locked
			? 'Queued for its next turn. Unlock with the control password first.'
			: 'Queued for its next turn — there is no terminal to open for a Codex session.'
		say.className = 'm-0 mb-1.5 text-[0.78rem] text-faint'
	}
	draw()

	const submit = async () => {
		if (pass.value.trim()) {
			setControl(pass.value)
			pass.value = ''
			draw()
		}
		const body = text.value.trim()
		if (!body) return
		// Disabled while in flight, and re-enabled in a finally: the panel learned this
		// the hard way — a fetch that never settles leaves a dead button and pressing it
		// "does nothing" for the rest of the session.
		go.disabled = true
		try {
			const r = await sendTo(s.id, body)
			if (r.ok) {
				text.value = ''
				say.textContent = r.note ? `Queued. ${r.note}` : 'Queued.'
				say.className = 'm-0 mb-1.5 text-[0.78rem] text-ok'
			} else {
				say.textContent = r.error ?? 'could not queue it'
				say.className = 'm-0 mb-1.5 text-[0.78rem] text-bad'
			}
		} finally {
			go.disabled = false
		}
	}
	go.addEventListener('click', (e) => {
		e.stopPropagation() // this queues a message, not the row's own detail
		void submit()
	})
	for (const el of [text, pass]) keepInside(el, () => void submit())
	box.append(pass, row)
	return box
}

/**
 * The last answer to "New character", per session, held across repaints.
 *
 * The list is rebuilt on every feed push, two seconds apart, and the reply usually
 * lands just before one. Kept only in the row's own element, "New character." would
 * show for a fraction of a second and an error might never be seen at all. Cleared
 * after a while, so an old answer is not mistaken for the latest one.
 */
const answers = new Map<string, { ok: boolean; text: string; at: number }>()
const ANSWER_FOR = 8_000

/**
 * "New character": the server picks this session a look no live session is wearing.
 *
 * Asked for in so many words — "a way to generate a new one if I don't like the one I
 * have". Gated on the control password like every other action that changes what
 * guildhall shows everyone, because the look is shared by every screen.
 */
export function lookBox(s: Session) {
	const box = document.createElement('div')
	box.className = '[grid-area:detail] mt-2 flex flex-col border-t border-line pt-2'

	const pass = passwordBox()
	const row = document.createElement('div')
	row.className = 'flex items-center gap-2.5'
	const go = document.createElement('button')
	go.type = 'button'
	go.textContent = 'New character'
	go.title = `Give ${s.proj} a different character in the office`
	// Outlined rather than filled: queuing a message is what this row is for when it
	// has a send box, and the gold fill is that action's. A new look is a secondary one.
	go.className = 'min-h-11 shrink-0 cursor-pointer rounded border border-gold bg-transparent px-3 font-bold text-gold hover:bg-gold hover:text-bg disabled:cursor-default disabled:opacity-50'
	const say = document.createElement('span')
	say.setAttribute('role', 'status')
	row.append(go, say)

	const draw = () => {
		pass.hidden = hasControl()
		const a = answers.get(s.id)
		const fresh = a && Date.now() - a.at < ANSWER_FOR
		say.textContent = fresh ? a.text : ''
		say.className = `min-w-0 text-[0.78rem] ${fresh ? (a.ok ? 'text-ok' : 'text-bad') : 'text-faint'}`
	}
	draw()

	const submit = async () => {
		if (pass.value.trim()) {
			setControl(pass.value)
			pass.value = ''
		}
		if (!hasControl()) {
			answers.set(s.id, { ok: false, text: 'Unlock with the control password first.', at: Date.now() })
			return draw()
		}
		go.disabled = true
		try {
			answers.set(s.id, { ...(await newLook(s)), at: Date.now() })
		} finally {
			// The same finally as the send box, for the same reason: a fetch that never
			// settles must not leave a dead button.
			go.disabled = false
			draw()
		}
	}
	go.addEventListener('click', (e) => {
		e.stopPropagation() // this changes the character, not the row's own detail
		void submit()
	})
	keepInside(pass, () => void submit())
	box.append(pass, row)
	return box
}
