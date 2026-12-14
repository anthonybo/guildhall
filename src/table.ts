/**
 * The table under the town.
 *
 * Column order follows k9s: identity, then health, then the one free-text column,
 * then numbers, with age last. The flex column sits immediately left of the
 * numerics on purpose — a variable-width column with fixed columns on both sides
 * transmits its ragged edge in both directions, which is what makes a terminal
 * table look "all over the place".
 */
import { C, LOOK, R, ago, bg, bold, clip, fg, gauge, levelGlyph, padL, padR, tierOf, tokens, width, type RGB } from './theme.ts'
import { BUILD } from './version.ts'
import { available } from './update.ts'
import { cut, mixedHarness, needsAttention, order, type Session } from './data.ts'
import { harnessMark } from './screens.ts'

export type Row = { s: Session; line: string; extra?: string[] }

/**
 * The rest of what is known about a session, indented under its row.
 *
 * The table's flex column shows one truncated sentence, which answers "is this
 * moving" but not "what is it actually doing". This is the answer to the second
 * question, and it names the things the one-liner cannot fit — where it is
 * working, whether it has agents out, what it is waiting on.
 */
export function expansion(s: Session, total: number): string[] {
	const pairs: [string, string][] = [
		['doing', s.doing || '—'],
		['title', s.title || '—'],
		['folder', s.cwd],
		['level', `${s.level} ${tierOf(s.level).name} · ${tokens(s.xp)} xp · ${s.turns} turns`],
		['context', s.ctxUsed ? `${tokens(s.ctxUsed)} of ${tokens(s.ctxLimit)}` : 'nothing yet'],
	]
	if (s.agents) pairs.splice(1, 0, ['agents', s.agents])
	// The team this session leads, one teammate each, active ones first. Plain text on
	// purpose: this is the data being made visible so it can be looked at, before anybody
	// decides how the room should draw it.
	if (s.team?.members.length) {
		const ms = [...s.team.members].sort((a, b) => Number(b.active) - Number(a.active))
		pairs.splice(1, 0, ['team', ms.map((m) => `${m.active ? '●' : '○'} ${m.name}`).join('  ')])
	}
	if (s.waitingFor) pairs.splice(1, 0, ['waiting on', s.waitingFor])
	// The project column is a fixed width and cannot carry a journey, so the row
	// keeps the stable name and the detail says where the work actually is.
	if (s.away) pairs.splice(1, 0, ['working in', `${s.away} — still called ${s.proj} until it settles`])
	if (s.last && s.last !== s.doing) pairs.push(['last said', s.last])

	const w = Math.max(...pairs.map(([k]) => k.length))
	return pairs.map(([k, v]) => clip(`      ${fg(C.faint)}${padR(k, w)}${R}  ${fg(C.muted)}${cut(v, Math.max(10, total - w - 10))}${R}`, total))
}

const GUTTER = 2
const W_TAB = 4
const W_PROJ = 13
const W_STATE = 2 + Math.max(...Object.values(LOOK).map((l) => l.label.length))
const W_CTX = 12
const W_IDLE = 4
const W_LVL = 2
/**
 * One cell for which harness a session belongs to.
 *
 * Its own column, and BOTH harnesses get a mark. The first version marked only Codex
 * and left Claude Code identified by absence, which is not a distinction anybody can
 * read — you cannot tell "this is Claude" from "this column means nothing on this row".
 *
 * The glyph and its colour come from `harnessMark`, which is also what the browser row
 * draws; see the note there for why they are glyphs and not the vendors' logos.
 */
const W_AGENT = 1

/**
 * Identity is never dropped.
 *
 * The project column used to disappear below 84 columns, which left a row
 * identified only by a tab number — you could read what a session was doing but
 * not which one it was, and the table has one job. It narrows instead, and the
 * context gauge is what goes when there is genuinely no room: a bar you cannot
 * read is worth less than knowing whose row you are looking at.
 */
export function tableWidths(total: number, mixed = false) {
	const proj = total >= 84 ? W_PROJ : total >= 62 ? 9 : 7
	const showCtx = total >= 70
	const fixed = GUTTER + W_TAB + (mixed ? W_AGENT + 1 : 0) + W_LVL + proj + W_STATE + (showCtx ? W_CTX : 0) + W_IDLE
	const gaps = showCtx ? 7 : 6
	return { proj, showCtx, flex: Math.max(10, total - fixed - gaps) }
}

export function header(total: number, mixed = false) {
	const { proj, showCtx, flex } = tableWidths(total, mixed)
	const cells = [
		' '.repeat(GUTTER),
		padL('TAB', W_TAB),
		// no heading: a one-cell column of glyphs has nothing to abbreviate
		mixed ? padL('', W_AGENT) : '',
		padL('LV', W_LVL),
		padR('PROJECT', proj),
		padR('STATUS', W_STATE),
		padR('DOING NOW', flex),
		showCtx ? padR('CONTEXT', W_CTX) : '',
		padL('IDLE', W_IDLE),
	].filter((c) => c !== '')
	return `${fg(C.faint)}${cells.join(' ')}${R}`
}

/**
 * `colourOf` is the room's own project colour — the same hue as that project's
 * carpet and nameplate upstairs. Sharing it makes the two halves of the screen one
 * view: a character you notice in the office has a row down here in the same
 * colour, and scanning the table for a project becomes a colour match rather than
 * reading ten near-identical grey words.
 */
export function rows(list: Session[], total: number, selected?: string, colourOf?: (proj: string) => RGB, open?: Set<string>): Row[] {
	const mixed = mixedHarness(list)
	const { proj: wProj, showCtx, flex } = tableWidths(total, mixed)
	return order(list).map((s) => {
		const look = LOOK[s.state]
		const attention = needsAttention(s)
		const sel = s.id === selected
		const frac = s.ctxUsed / s.ctxLimit
		// the gutter is reserved for one thing only: a column that is blank on
		// nine rows out of ten is the loudest thing on the screen
		const gutter = attention ? `${fg(LOOK.needs.color)}▸${R} ` : '  '
		const ctx = s.ctxUsed
			? `${gauge(frac, 6)} ${fg(frac > 0.9 ? C.fillHot : C.muted)}${padL(`${Math.round(frac * 100)}%`, 4)}${R}`
			: `${fg(C.faint)}${padR('', W_CTX)}${R}`
		const cells = [
			gutter,
			`${fg(C.faint)}${padL(`${open?.has(s.id) ? '⌄' : ''}${s.tab ? `⌘${s.tab}` : '·'}`, W_TAB)}${R}`,
			// which harness, in the colour the room uses for that desk's mug — only when
			// the list actually holds more than one
			mixed ? `${fg(harnessMark(s.agent).color)}${padL(harnessMark(s.agent).glyph, W_AGENT)}${R}` : '',
			// level is identity, so it sits beside the tab rather than with the status
			`${bg(tierOf(s.level).color)}${fg(C.night)}${padL(levelGlyph(s.level), W_LVL)}${R}`,
			// the project's own colour from the room, and bold — this is the column you
			// scan down, so it has to win against the sentence beside it
			`${bold}${fg(colourOf?.(s.proj) ?? C.label)}${padR(cut(s.proj, wProj), wProj)}${R}`,
			`${fg(look.color)}${padR(`${look.glyph} ${look.label}`, W_STATE)}${R}`,
			`${fg(s.state === 'parked' ? C.muted : C.label)}${padR(cut(s.doing || '—', flex), flex)}${R}`,
			showCtx ? padR(ctx, W_CTX) : '',
			`${fg(C.faint)}${padL(ago(s.stale), W_IDLE)}${R}`,
		].filter((c) => c !== '')
		const line = cells.join(' ')
		return {
			s,
			line: sel ? `${bg(C.selBg)}${padR(clip(line, total), total)}${R}` : clip(line, total),
			extra: open?.has(s.id) ? expansion(s, total) : undefined,
		}
	})
}

/** One line spelling out the selected session, where there is room for a sentence. */
export function detail(s: Session | undefined, total: number) {
	if (!s) return ['', '']
	const ctx = s.ctxUsed ? `${tokens(s.ctxUsed)}/${tokens(s.ctxLimit)} context` : 'no context yet'
	// `distinct` only appears when another live session answers to the same name, so
	// the detail line can say which of them you are looking at.
	const meta = `${s.proj}${s.away ? ` → ${s.away}` : s.distinct ? ` ${s.distinct}` : ''}${s.tab ? ` · ⌘${s.tab}` : ''} · lv${s.level} ${tierOf(s.level).name} · ${s.turns} turns · ${ctx}`
	return [
		clip(`${fg(C.gold)}◆ ${fg(C.label)}${bold}${cut(s.title, Math.max(20, total - width(meta) - 6))}${R}  ${fg(C.faint)}${meta}${R}`, total),
		clip(`${fg(C.muted)}  ${cut(s.doing || s.last || '—', total - 4)}${R}`, total),
	]
}

/**
 * The keep-awake state, in three states rather than two.
 *
 * "Armed but nobody working" and "switched off" are different facts with the same
 * consequence right now, and conflating them means you cannot tell a disabled
 * feature from a quiet room. Each state carries three redundant signals — colour,
 * glyph and wording — so it survives a colour-blind reader or a mono terminal,
 * and every colour is one of the measured-contrast values rather than a dim grey.
 *
 * OFF is amber, not grey: it is the state in which you can lose an overnight
 * build, which is worth noticing rather than hiding.
 */
export function awakeBadge({ armed, holding, always }: { armed: boolean; holding: boolean; always?: boolean }, compact = false) {
	if (compact) {
		// glyph and one word. The full sentence is a luxury of a wide terminal; the
		// state itself still reads, and the panel spells it out.
		if (always) return `${fg(C.gold)}◉ ${bold}never${R}`
		if (holding) return `${fg(C.fillOk)}● ${bold}awake${R}`
		if (armed) return `${fg(C.screenEdit)}◐ awake${R}`
		return `${fg(C.fillWarn)}○ sleeps${R}`
	}
	// FORCED is its own state and outranks the rest, because it is the one that outlives
	// a restart: a laptop that will never sleep until somebody changes a setting should
	// say so, not read as an ordinary hold that will end when the work does.
	if (always) return `${fg(C.gold)}◉${fg(C.label)} ${bold}never sleeps${R}${fg(C.gold)} · held whatever the room is doing${R}`
	// The rule, not the switch position. "awake ON" invited the reading that the
	// machine would never sleep, when what it actually promises is narrower: sleep
	// is blocked WHILE something is working, and released the moment it stops.
	// Naming the condition is the whole job of this badge.
	if (holding) return `${fg(C.fillOk)}●${fg(C.label)} ${bold}holding awake${R}${fg(C.fillOk)} · work in progress${R}`
	if (armed) return `${fg(C.screenEdit)}◐${fg(C.label)} awake ${bold}when working${R}${fg(C.screenEdit)} · idle, may sleep${R}`
	return `${fg(C.fillWarn)}○${fg(C.label)} ${bold}sleeps normally${R}${fg(C.fillWarn)} · never held${R}`
}

/**
 * `build` is overridable so the documentation image can leave it out. Baking the
 * commit hash into a screenshot means the file changes on every single commit,
 * which buries a real appearance change in noise — the picture should move when
 * the app looks different, not when anything at all happens.
 */
export type Share = { on: boolean; port: number; error?: string; handover?: boolean }

/**
 * Sharing is only ever shown when it is ON, or when it failed to start.
 *
 * The opposite of the awake badge, deliberately. Awake has three states you want
 * to tell apart at a glance; sharing has one state worth announcing — that this
 * machine is currently answering on the network — and saying "off" on every other
 * frame would train the eye to ignore the place the warning appears.
 */
function shareBadge(share?: Share, compact = false) {
	/**
	 * A busy port is not a failure, it is the arrangement: the headless service takes
	 * the port at login, so a room opened afterwards cannot have it and does not need
	 * it — the browser view is up, served by the thing that took it. The header is
	 * where this is read and it truncates, so the SHORT label carries the meaning;
	 * appending the detail after "share failed" left it saying "⚠ share fa" at a normal
	 * width, which is alarming and wrong.
	 *
	 * Read from `handover`, NOT by searching the message for "already served". That
	 * string match is how this broke: a later commit improved the message to name the
	 * holder and its pid, the words stopped matching, and every handover started
	 * reporting "share failed" while the browser view worked perfectly. A user-visible
	 * state must not depend on the wording of a sentence somebody is free to improve.
	 */
	// `compact` matters here, and ignoring it is what pushed the header onto a second
	// line on a small screen. The ladder in `summary` shrinks the right-hand side by
	// asking each badge for its compact form; a badge that returns the same string
	// either way makes that ladder a no-op, and the line then overflows the width it
	// was measured against. ":4208" alone still says which port and that it is up.
	if (share?.handover) return compact ? `  ${fg(C.screenAgent)}◉ :${share.port}${R}` : `  ${fg(C.screenAgent)}◉ :${share.port} by daemon${R}`
	if (share?.error) return `  ${fg(C.fillHot)}⚠ share failed${compact ? '' : `${fg(C.muted)} · ${share.error}`}${R}`
	if (!share?.on) return ''
	if (compact) return `  ${fg(C.screenAgent)}◉ :${share.port}${R}`
	return `  ${fg(C.screenAgent)}◉ ${bold}sharing${R}${fg(C.screenAgent)} · :${share.port}${R}`
}

export function summary(list: Session[], total: number, awake: { armed: boolean; holding: boolean }, build = BUILD, share?: Share) {
	const counts: Record<string, number> = {}
	for (const s of list) counts[s.state] = (counts[s.state] ?? 0) + 1
	const pills = (['error', 'needs', 'working', 'shell', 'review', 'done', 'parked'] as const)
		.filter((k) => counts[k])
		.map((k) => `${fg(LOOK[k].color)}${LOOK[k].glyph}${fg(C.label)} ${counts[k]} ${LOOK[k].label}${R}`)
	// Two halves, and the RIGHT one wins. Everything was one string clipped from
	// the end, so on a 120-column terminal the machine-state badges fell off — the
	// "this is answering on the network" warning was the very first thing to go,
	// which is exactly backwards. Counts are recoverable by looking at the room;
	// whether a listener is open is not.
	// An update is worth mentioning once, not announcing. The version simply stops
	// being chrome-grey and picks up a small arrow — enough to notice on a glance
	// you were making anyway, and nothing to dismiss.
	const newer = build ? available() : null
	const stamp = build
		? newer
			? `${fg(C.screenAgent)}⇡ v${build}${R}  `
			: `${fg(C.faint)}v${build}${R}  `
		: ''
	const head = `${bold}${fg(C.gold)} GUILDHALL ${R}${stamp}${fg(C.faint)}${list.length} sessions${R}`

	/**
	 * The badges shrink before they shove.
	 *
	 * Making the right half win was correct — an open network listener must not be
	 * the first thing a narrow terminal drops — but taken absolutely it ate the
	 * whole header: two full-sentence badges are ~56 columns, so on a split pane
	 * there was no room left and the name and version vanished entirely. Try the
	 * full pair, then abbreviated, then drop the awake badge, which is the one a
	 * glance can most afford to lose. Identity is never a candidate.
	 */
	const MIN_HEAD = width(head)
	let right = `${awakeBadge(awake)}${shareBadge(share)}`
	if (total - width(right) - 2 < MIN_HEAD) right = `${awakeBadge(awake, true)}${shareBadge(share, true)}`
	if (total - width(right) - 2 < MIN_HEAD) right = shareBadge(share, true).trimStart()

	const room = total - width(right) - 2
	if (room < 16) return clip(head, total)

	// Drop whole pills rather than slicing one in half. Character-clipping left a
	// bare glyph with no count attached — a mark that means nothing and reads as a
	// rendering fault rather than as "there was not room for this".
	let used = width(head)
	const kept: string[] = []
	for (const p of pills) {
		const next = used + 2 + width(p)
		if (next > room) break
		kept.push(p)
		used = next
	}
	/**
	 * Clipped as a WHOLE, not just the left-hand side.
	 *
	 * `right` used to be appended after the clip, so the width `room` was measured
	 * against bounded only the head and the pills. Any badge wider than the ladder
	 * expected — one that ignores `compact`, as the handover badge did — overflowed the
	 * terminal and wrapped onto a second line. A header that wraps is worse than one
	 * that is missing a badge, because it moves everything below it.
	 */
	return clip(`${clip(head + (kept.length ? '  ' + kept.join('  ') : ''), room)}  ${right}`, total)
}

export function footer(
	total: number,
	hidden: number,
	faultsOnly: boolean,
	mode: string,
	awake: { armed: boolean; holding: boolean; always?: boolean } = { armed: true, holding: false },
	desks = false,
) {
	// `a awake on` read as a claim that awake WAS on, when it meant "press this to
	// turn it on" — the exact opposite of the truth. Every other hint here names an
	// action, so this one does too, and it carries the state colour because the
	// footer is where you are looking when you reach for the key.
	// FOUR states, because "always" is a different fact from "holding right now" and the
	// one you most need to see: a machine that will never sleep should never be a silent
	// setting. `◉` is filled-with-a-ring, so it reads as more than `●` at a glance.
	const dot = awake.always ? C.gold : awake.holding ? C.fillOk : awake.armed ? C.screenEdit : C.fillWarn
	const glyph = awake.always ? '◉' : awake.holding ? '●' : awake.armed ? '◐' : '○'
	// Names the next state, like every other hint on this line.
	const verb = awake.always ? 'allow sleep' : awake.armed ? 'never sleep' : 'keep awake'
	const awakeHint = `${fg(C.faint)}a ${fg(dot)}${glyph} ${verb}${R}`

	// `?` comes FIRST, in gold. The line is clipped from the right, so anything at
	// the tail is what a narrow terminal loses — and the hint for "how do I find
	// out what any of this means" is the last thing that should disappear.
	// `w` names what it gives you, not what it toggles off: from the wall the way back is
	// the same key, and "w room" would read as "press w for the room" while standing in it.
	// `w` names what it gives you, not what it toggles off: from the wall the way back is
	// the same key, and "w room" would read as "press w for the room" while standing in it.
	// `m` is the same idea for the desk-screens room, which is a view rather than a mode.
	const bits = ['↑↓ move', '⏎ jump to tab', `f ${faultsOnly ? 'all' : 'faults'}`, `m ${desks ? 'pods' : 'desks'}`, mode === 'screens' ? 'w room' : 'w screens', `tab ${mode}`]
	const tailBits = ['r redraw', 'q quit']
	const line =
		` ${bold}${fg(C.gold)}? help${R}${fg(C.faint)}  ·  ${bits.join('  ·  ')}  ·  ${R}${awakeHint}${fg(C.faint)}  ·  ${tailBits.join('  ·  ')}${R}`
	const tail = hidden ? `  ${fg(C.faint)}+${hidden} not seated${R}` : ''
	return clip(`${line}${tail}`, total)
}

/**
 * The newest thing a remote device typed into this machine.
 *
 * Deliberately loud. Control is the one feature here that can change anything,
 * and the person at the keyboard is the only one who can notice it being abused
 * — so this takes a row of the room rather than hiding in a log file, and it
 * names the project so "which session did that go to" needs no investigation.
 */
export function remoteLine(e: { at: number; proj: string; text: string; ok: boolean; by?: string }, cols: number) {
	const when = new Date(e.at).toLocaleTimeString()
	const mark = e.ok ? '⇢' : '✗'
	// `by` names a grant when one did it, so a send from another computer is told apart
	// from one from the phone; no project for a line about a grant itself.
	const head = ` ${mark} ${e.by ?? 'remote'}${e.proj ? ` → ${e.proj}` : ''} ${when}  `
	const room = Math.max(0, cols - [...head].length - 1)
	const body = cut(e.text, room)
	const tint = e.ok ? C.screenAgent : LOOK.error.color
	return `${bg(tint)}${fg(C.ink)}${bold}${head}${R}${bg(C.night)}${fg(tint)} ${body.padEnd(Math.max(0, room - 1))}${R}`
}

/**
 * A text-entry prompt, pinned to the bottom row.
 *
 * The help panel grew past the height of a real terminal, so the control
 * password section — its prompt, its character count and its rejection
 * messages — ended up below the fold. You could press `c`, type a password and
 * hit return with no visible evidence any of it had happened, and a refusal for
 * being too short looked identical to nothing at all.
 *
 * So entry does not live in the panel. It takes the last row of the screen,
 * which no amount of content above it can push out of view.
 */
export function promptLine(label: string, typed: number, note: string, cols: number) {
	const dots = '●'.repeat(Math.min(typed, 32))
	const head = ` ${label} `
	const body = `${dots}${dots ? ' ' : ''}${typed} typed · ⏎ save · ⌫ fix · esc cancel${note ? ` · ${note}` : ''}`
	const room = Math.max(0, cols - width(head) - 1)
	const tint = note ? LOOK.needs.color : C.gold
	return `${bg(tint)}${fg(C.ink)}${bold}${head}${R}${bg(C.night)}${fg(tint)} ${padR(clip(body, room), Math.max(0, room - 1))}${R}`
}

/** A single call to action on the bottom row, for something the panel is too
 *  tall to show. Same reasoning as `promptLine`. */
export function hintLine(text: string, cols: number) {
	const room = Math.max(0, cols - 2)
	return `${bg(LOOK.needs.color)}${fg(C.ink)}${bold} ${padR(clip(text, room), room)}${R}`
}
