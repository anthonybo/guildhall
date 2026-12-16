/**
 * The name Codex gives each chat (`thread_name`), from `~/.codex/session_index.jsonl`.
 *
 * A rollout carries the conversation but not its title, so a Codex session in the home
 * folder was named after the folder ("ab089", 2026-12-15) while Codex's own list and the
 * terminal title said "Enable background gameplay". The index is one JSON line per change,
 * `{"id","thread_name","updated_at"}`; a later line for the same id wins.
 *
 * Read again only when the file's size or mtime moves: it is small (hundreds of bytes),
 * but the poll runs every two seconds.
 */
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const indexPath = () => process.env.GUILDHALL_CODEX_INDEX || path.join(os.homedir(), '.codex', 'session_index.jsonl')

/** Past this, an index is not read: a title list has no business being this big. */
const MAX_BYTES = 4 << 20

let seen: { file: string; size: number; mtime: number; names: Map<string, string> } | null = null

export function threadNames(file = indexPath()): Map<string, string> {
	let st: fs.Stats
	try {
		st = fs.statSync(file)
	} catch {
		return new Map()
	}
	if (seen && seen.file === file && seen.size === st.size && seen.mtime === st.mtimeMs) return seen.names
	const names = new Map<string, string>()
	if (st.size <= MAX_BYTES) {
		let text = ''
		try {
			text = fs.readFileSync(file, 'utf8')
		} catch {
			return seen?.names ?? names
		}
		for (const line of text.split('\n')) {
			if (!line.trim()) continue
			try {
				const j = JSON.parse(line) as { id?: unknown; thread_name?: unknown }
				if (typeof j.id === 'string' && typeof j.thread_name === 'string' && j.thread_name.trim()) names.set(j.id.toLowerCase(), j.thread_name.trim())
			} catch {
				// A line being written right now; the next read has it whole.
			}
		}
	}
	seen = { file, size: st.size, mtime: st.mtimeMs, names }
	return names
}

/**
 * The one thread whose name is `name`, or undefined when none or several are. For a
 * terminal host that knows a pane runs Codex but not which thread (herdr reports no
 * session id for Codex): its title is the thread's name. Two threads with the same name
 * match nothing, rather than seating one chat in the other's pane.
 */
export function threadIdByName(name: string, file?: string): string | undefined {
	const want = name.trim()
	if (!want) return undefined
	let found: string | undefined
	for (const [id, n] of threadNames(file)) {
		if (n !== want) continue
		if (found) return undefined
		found = id
	}
	return found
}

/** Tests only. */
export const resetThreadNames = () => {
	seen = null
}
