/**
 * Claude Code as an `Agent`. Always on: it is what guildhall was built to watch.
 *
 * The history view reads its transcripts through data/history.ts, which stays where it is
 * because the browser bundle and the closed-session list import it too.
 */
import { historyAfter, historyPage, imageAt } from '../../data/history.ts'
import type { Agent } from '../types.ts'
import { claudeRows } from './rows.ts'

export const claude: Agent = {
	name: 'claude',
	on: () => true,
	rows: claudeRows,
	history: { page: historyPage, after: historyAfter, image: imageAt },
}
