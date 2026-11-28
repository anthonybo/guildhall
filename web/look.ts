/**
 * Asking the server for a different character for one session.
 *
 * Kept apart from the button (rowactions.ts) so it can be tested without a page: it
 * touches no DOM, only the one request helper every control action already shares.
 * That helper is the point — it carries the password header, the deadline and the
 * error wording, and a second fetch here would be a second idea of all three.
 */
import type { Session } from '../src/data/types.ts'
import { api } from './termstate.ts'

export type LookResult = { ok: boolean; text: string }

/**
 * `POST /api/look`, and the session patched in place on success.
 *
 * In place because the list and the room are both drawing the very objects the last
 * feed delivered, so the room shows the new character on its next frame instead of
 * up to two seconds later at the next push. The push then carries the same values
 * from the server — the look is the server's (src/data/looks.ts), this only gets
 * there first.
 */
export async function newLook(s: Pick<Session, 'id' | 'palette' | 'hueShift'>): Promise<LookResult> {
	const r = (await api('/api/look', {
		method: 'POST',
		headers: { 'content-type': 'application/json' },
		body: JSON.stringify({ id: s.id }),
	})) as Awaited<ReturnType<typeof api>> & { palette?: unknown; hueShift?: unknown }
	if (r.ok && typeof r.palette === 'number' && typeof r.hueShift === 'number') {
		s.palette = r.palette
		s.hueShift = r.hueShift
		return { ok: true, text: 'New character. Every screen shows it from the next update.' }
	}
	// A 404 means the session ended between the row being drawn and the press; the
	// server's own words ("no such session") read as a fault in guildhall rather than that.
	if (r.status === 404) return { ok: false, text: 'That session has ended.' }
	return { ok: false, text: r.error ?? 'could not change the character' }
}
