/**
 * Codex as an `Agent`: off unless switched on, because a second harness is additive and
 * must be switchable off if reading it ever regresses (docs/codex.md).
 *
 * Its rows carry no seat of their own: the terminal hosts record a Codex pane by thread id
 * the way they record a Claude one by session id, so the caller's lookup finds the tab.
 * Measured: a live Codex thread matched its cmux tab by id exactly. With a tab, a Codex row
 * gets the terminal panel (screen, keys, typing) instead of a queue box.
 */
import type { Agent } from '../types.ts'
import { codexSessions } from './sessions.ts'

export const codex: Agent = {
	name: 'codex',
	on: (f) => !!f.codex,
	// Already in a stable order (project, then id), which is the order new ones are dealt in.
	rows: ({ now }) => {
		const rows = codexSessions(now)
		return { rows, deal: rows.map((s) => s.id) }
	},
}
