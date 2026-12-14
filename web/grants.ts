/**
 * Approving another computer's request for control, and ending grants early — see
 * src/grants.ts. Shown only in a browser that holds the control password, since every
 * call here needs it, and the panel stays empty and hidden while there is nothing to say.
 *
 * Polled every five seconds while the page is visible. A refused password STOPS the poll
 * until the password changes: the server counts each refusal toward the lockout, and a
 * timer re-sending a stale password is how a phone once locked itself out with nobody
 * touching it (see termpass.ts).
 */
import { KEY } from './termstate.ts'

const POLL_MS = 5000
const CHOICES: [number, string][] = [
	[15, '15 min'],
	[60, '1 h'],
	[480, '8 h'],
]

type Pending = { id: string; from: string; label: string; code: string; minutes: number }
type Active = { id: string; from: string; label: string; expires: number }

let el: HTMLElement
/** The password the server last refused; not tried again until it changes. */
let refused: string | null = null
/** What is on screen, so an unchanged answer is not rebuilt every five seconds. */
let shown = ''

const pass = () => sessionStorage.getItem(KEY) ?? ''
const hhmm = (t: number) => new Date(t).toTimeString().slice(0, 5)

function button(text: string, cls: string, act: () => void) {
	const b = document.createElement('button')
	b.type = 'button'
	b.textContent = text
	b.className = `min-h-9 cursor-pointer rounded border px-3 ${cls}`
	b.addEventListener('click', act)
	return b
}

async function call(path: string, body?: object) {
	const res = await fetch(path, {
		method: body ? 'POST' : 'GET',
		headers: { 'x-guildhall-control': pass(), 'content-type': 'application/json' },
		body: body && JSON.stringify(body),
		signal: AbortSignal.timeout(10_000),
	})
	if (res.status === 401) refused = pass()
	return res
}

const who = (g: { from: string; label: string }) => (g.label ? `${g.from}, which says it is “${g.label}”,` : g.from)

function render(pending: Pending[], active: Active[]) {
	el.replaceChildren()
	el.hidden = !pending.length && !active.length
	for (const p of pending) {
		const row = document.createElement('div')
		row.className = 'flex flex-wrap items-center gap-2 py-1.5'
		const text = document.createElement('p')
		text.className = 'm-0 basis-full text-label'
		text.textContent = `${who(p)} asks to control this computer. Approve only if it shows this code:`
		const code = document.createElement('span')
		code.className = 'font-bold text-3xl tracking-[0.2em] text-gold'
		code.textContent = p.code
		const pick = document.createElement('select')
		pick.className = 'min-h-9 rounded border border-line bg-bg px-2 text-label'
		pick.setAttribute('aria-label', 'for how long')
		for (const [m, label] of CHOICES) pick.add(new Option(label, String(m), false, m === p.minutes))
		const yes = button('Approve', 'border-gold bg-gold font-bold text-bg', () => void act('/api/grant/approve', { id: p.id, minutes: Number(pick.value) }))
		const no = button('Deny', 'border-line bg-transparent text-muted', () => void act('/api/grant/deny', { id: p.id }))
		row.append(text, code, pick, yes, no)
		el.append(row)
	}
	for (const g of active) {
		const row = document.createElement('div')
		row.className = 'flex flex-wrap items-center gap-2 py-1 text-muted'
		const text = document.createElement('span')
		text.textContent = `${who(g)} may control this computer until ${hhmm(g.expires)}`
		row.append(text, button('Revoke', 'border-line bg-transparent text-hot', () => void act('/api/grant/revoke', { id: g.id })))
		el.append(row)
	}
}

async function act(path: string, body: object) {
	try {
		await call(path, body)
	} catch {
		// the next poll shows whatever is true now
	}
	shown = ''
	void poll()
}

async function poll() {
	const p = pass()
	if (!p || p === refused || document.visibilityState !== 'visible') return
	try {
		const res = await call('/api/grants')
		if (!res.ok) return void (el.hidden = true)
		const data = (await res.json()) as { pending: Pending[]; active: Active[] }
		// ageMs changes every poll and nothing shows it, so it does not count as a change
		const key = JSON.stringify([data.pending.map((x) => [x.id, x.code, x.minutes]), data.active])
		if (key === shown) return
		shown = key
		render(data.pending, data.active)
	} catch {
		// unreachable for a moment; the feed's own banner says so
	}
}

export function mountGrants(node: HTMLElement) {
	el = node
	void poll()
	setInterval(() => void poll(), POLL_MS)
	document.addEventListener('visibilitychange', () => void poll())
}
