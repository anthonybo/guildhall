/**
 * The harnesses guildhall reads, in order, and the questions that need all of them.
 *
 * Order matters twice: it is the order rows are listed in before sorting, and the order
 * new sessions are dealt a character in. Claude Code first, then Codex, then Qwen Code —
 * so turning a later harness on never moves anyone who was already seated.
 */
import type { Agent, Flags, History } from './types.ts'
import { claude } from './claude/index.ts'
import { codex } from './codex/index.ts'
import { qwen } from './qwen/index.ts'

export type { Agent, AgentName, Flags, Poll, Rows } from './types.ts'

export const AGENTS: readonly Agent[] = [claude, codex, qwen]

/** The ones this poll reads. */
export const enabledAgents = (flags: Flags) => AGENTS.filter((a) => a.on(flags))

/**
 * The history for one session id, from whichever harness it belongs to.
 *
 * Asked in order, first answer wins. Ids do not collide: Claude and Qwen both use UUIDs
 * for different files in different directories, and each reader answers `null` for an
 * id it has no transcript for.
 */
function firstOf<T>(ask: (h: History) => T | null | undefined): T | null {
	for (const a of AGENTS) {
		if (!a.history) continue
		const got = ask(a.history)
		if (got) return got
	}
	return null
}

export const historyPage = (id: string, before?: number, want?: number) => firstOf((h) => h.page(id, before, want))
export const historyAfter = (id: string, after: number) => firstOf((h) => h.after(id, after))
export const imageAt = (id: string, ref: string) => firstOf((h) => h.image?.(id, ref))
