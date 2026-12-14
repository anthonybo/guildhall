/**
 * Qwen Code as an `Agent` — the coding agent the local Qwen4 model runs under, in a terminal
 * (`qwen`) or in the Qwen4 app's Web Shell (`qwen serve`). Off unless switched on, like
 * Codex: a harness is additive, and must be switchable off if reading it ever regresses.
 *
 * A session in a herdr pane can be read and typed into like a Claude one; one in the Web
 * Shell is shown but has no terminal, so it is read-only (BACKLOG.md has the idea of typing
 * into it over the Web Shell's own HTTP API).
 */
import { afterIn, pageIn } from '../../data/history.ts'
import type { Agent } from '../types.ts'
import { qwenHome } from './registry.ts'
import { qwenRows } from './rows.ts'
import { entriesOf, transcriptOf } from './transcript.ts'

/** The transcript, for the history view. The walk is throttled inside, but a history is
 *  opened on purpose, so a found path is reused and an unknown id costs at most one walk. */
const fileOf = (id: string) => transcriptOf(qwenHome(), id)

export const qwen: Agent = {
	name: 'qwen',
	on: (f) => !!f.qwen,
	rows: (poll) => qwenRows(poll),
	history: {
		page: (id, before, want) => {
			const f = fileOf(id)
			return f ? pageIn(f, entriesOf, before, want) : null
		},
		after: (id, after) => {
			const f = fileOf(id)
			return f ? afterIn(f, entriesOf, after) : null
		},
	},
}
