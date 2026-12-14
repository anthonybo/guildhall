/**
 * Everything guildhall knows, assembled.
 *
 * Nothing is installed and no session is instrumented: each harness already writes its own
 * registry and transcripts, and the terminal hosts already know their panes. Each harness
 * is read by its own module under `agents/` (agents/types.ts is the interface), and which
 * tab to jump to comes from the terminal hosts under `terminal/`.
 *
 * What is left here is what is the same for every harness: one terminal snapshot per poll,
 * the characters each session is dealt, and labels for rows that share a name.
 */
import { stableLooks } from './data/looks.ts'
import { seatFields, seatsOf, snapshots } from './terminal/index.ts'
import type { Session } from './data/types.ts'
import { enabledAgents } from './agents/index.ts'

export type { Digest, Registry, Session, State } from './data/types.ts'
export { RANK } from './data/types.ts'
export { levelFor, xpForLevel, xpOf } from './data/score.ts'
export { cut, firstSentence } from './data/describe.ts'
export { transcriptIndex } from './data/transcript.ts'
export { mixedHarness, needsAttention, order } from './data/select.ts'
export { liveSessions } from './data/registry.ts'
export { fold, pairByTty } from './agents/claude/rows.ts'

/**
 * Every live session, as the room and the browser see them.
 *
 * `codex` and `qwen` are passed in rather than read from the config here, so this stays
 * free of a file read on a path that runs every two seconds — and so a test can ask for a
 * harness without writing a config file. Both default to false, which is every existing
 * caller's behavior.
 */
export function collect(codex = false, qwen = false): Session[] {
	// One snapshot per host per poll, shared by every lookup below.
	const snaps = snapshots()
	const poll = { now: Date.now(), snaps, tabs: seatsOf(snaps) }
	const answers = enabledAgents({ codex, qwen }).map((a) => ({ a, ...a.rows(poll) }))
	// Each session keeps the look it was first given (data/looks.ts); this order only
	// decides how NEW sessions are dealt, harness by harness, so switching one on never
	// re-deals anyone already seated.
	const looks = stableLooks(answers.flatMap((x) => x.deal))
	const rows = answers.flatMap(({ a, rows }) =>
		rows.map((s) => {
			// Claude places its own rows (by session id, then by tty for a background job).
			// Every other harness is found by id in the hosts' map: cmux and herdr record an
			// agent's pane by its session or thread id, the same id the row carries.
			const tab = a.name === 'claude' ? undefined : poll.tabs.get(s.id)
			const row = tab ? { ...s, ...seatFields(tab) } : a.name === 'claude' ? s : { ...s }
			const look = looks.get(s.id)
			if (look) {
				row.palette = look.palette
				row.hueShift = look.hueShift
			}
			return row
		}),
	)
	return disambiguate(rows)
}

/**
 * Give rows that share a name a way to be told apart.
 *
 * A project name is a good label and not an identity: three live sessions can all
 * be `tidepool` — one whose directory it is, and two rooted at the container whose
 * tool calls keep landing there. Three identical rows is a list you cannot act on,
 * and it is not hypothetical; it happened with `pressroom` too.
 *
 * The tab is the discriminator worth showing when there is one — it is what you
 * would actually type to get there. Falling back to the session id's first four
 * characters is dull, but it is the only thing guaranteed to be unique, and a dull
 * unique label beats an elegant ambiguous one.
 *
 * Only set when a name really is shared, so the ordinary one-session-per-project
 * case stays clean. Across harnesses too: two sessions called `guildhall` need telling
 * apart whichever harness they came from.
 */
function disambiguate(list: Session[]): Session[] {
	const counts = new Map<string, number>()
	for (const s of list) counts.set(s.proj, (counts.get(s.proj) ?? 0) + 1)
	for (const s of list) {
		if ((counts.get(s.proj) ?? 0) < 2) continue
		s.distinct = s.tab ? `⌘${s.tab}` : s.id.slice(0, 4)
	}
	return list
}
