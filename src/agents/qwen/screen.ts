/**
 * What a Qwen Code pane's screen says: where its input box is, and whether it is waiting
 * for someone to allow something.
 *
 * The composer was measured on Qwen Code 0.30.0 in a scratch herdr pane: a `>` line between
 * the last two horizontal rules, holding the placeholder until something is typed.
 *
 *   ─────────────────────────────────────────────────────────────
 *   >   Type your message or @path/to/file
 *   ───────────────────────────────────────── Auto mode (tab to cycle) ──
 *
 * Like Claude Code's box but with `>` where Claude draws `❯`, which is what keeps the two
 * apart. The lower rule carries the approval mode inside it; it still starts with rules.
 *
 * The waiting-for-you rules are herdr's own (agent-detection/remote/qwen.toml, 2026.08.14),
 * which herdr maintains across Qwen Code's releases and locales. herdr cannot apply them
 * here itself: on Windows it does not recognize the pane as Qwen's (`agent explain` answers
 * agent_not_found), because Qwen Code runs as `node.exe … cli.js` behind a `cmd` wrapper.
 * Only the English strings are carried; the others are in that file if a locale needs them.
 */

const RULE = /^\s*─{20,}/
const PLACEHOLDER = /^\s*Type your message or @path\/to\/file\s*$/i

/** The text in Qwen's input box, '' when it is empty, or null when there is no box. */
export function qwenBox(screen: string): string | null {
	const lines = screen.split('\n')
	const rules: number[] = []
	lines.forEach((l, i) => {
		if (RULE.test(l)) rules.push(i)
	})
	if (rules.length < 2) return null
	const [a, b] = rules.slice(-2) as [number, number]
	const inside = lines.slice(a + 1, b)
	if (!inside.length || !/^\s*>(\s|$)/.test(inside[0]!)) return null
	const text = inside.join(' ').replace(/^\s*>/, '').trim()
	return PLACEHOLDER.test(text) ? '' : text
}

/** The last non-empty lines, where a dialog is drawn. */
const bottom = (screen: string, n: number) =>
	screen
		.split('\n')
		.filter((l) => l.trim())
		.slice(-n)

/**
 * Whether the pane is waiting for a person: a tool asking to be allowed, a question with
 * numbered answers, or the folder-trust prompt. herdr's rules, in its priority order.
 */
export function qwenWaiting(screen: string): boolean {
	const last = bottom(screen, 20)
	const text = last.join('\n').toLowerCase()
	// "⠏ Waiting for user confirmation..." — the spinner line while a tool waits.
	if (last.some((l) => /^\s*[⠁-⣿]\s+.*\.\.\.\s*$/.test(l)) && text.includes('waiting for user confirmation...')) return true
	// The tool confirmation dialog.
	if (text.includes('yes, allow once') && ['apply this change?', 'allow execution of:', 'allow execution of mcp tool', 'do you want to proceed?', 'shell command execution'].some((s) => text.includes(s))) return true
	// A question with numbered answers, or its key hint.
	if (last.some((l) => /^\s*[❯›]\s*(?:\[(?: |✓)\]\s*)?\d+\.\s+/.test(l) || /^\s*↑\/↓\s*:.*(?:Enter|Return)\s*:/.test(l))) return true
	if (text.includes('do you trust this folder?') && text.includes('trust folder (') && text.includes("don't trust (esc)")) return true
	return false
}
