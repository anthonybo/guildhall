/**
 * Reading a conversation backwards out of a transcript.
 *
 * The thing that has to hold is that paging loses NOTHING. A transcript is the only
 * record of the history — the terminal keeps none, because Claude Code draws on the
 * alternate screen where Ghostty hardcodes `scrollback-limit = 0` — so a page that
 * quietly drops entries produces a conversation with holes in it that reads as
 * complete. The first version did exactly that: it capped a page with
 * `entries.slice(-want * 4)` while leaving the cursor past everything it had read, so
 * the dropped entries were unreachable by any later page.
 *
 * So these tests walk a whole file to the beginning and assert every record comes back
 * exactly once, in order, across chunk boundaries.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

// Set before the import that reads it: PROJ_DIR is built from the home directory at
// module load. GUILDHALL_HOME rather than HOME, because `os.homedir()` reads USERPROFILE
// on Windows and ignores HOME, so setting HOME pointed the Windows run at the runner's
// real (empty) profile and every page came back null.
const HOME = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-history-'))
process.env.GUILDHALL_HOME = HOME

const { historyAfter, historyPage, imageAt } = await import('./history.ts')

const ID = 'aaaaaaaa-1111-2222-3333-bbbbbbbbbbbb'
const DIR = path.join(HOME, '.claude', 'projects', '-tmp-guildhall-fixture-orchard')

/** `n` turns of invented conversation, each padded so the file crosses chunk boundaries. */
function write(n: number, pad: number | ((turn: number) => number) = 0) {
	fs.mkdirSync(DIR, { recursive: true })
	const lines: string[] = []
	for (let i = 0; i < n; i++) {
		const width = typeof pad === 'number' ? pad : pad(i)
		const filler = width ? ' ' + 'x'.repeat(width) : ''
		lines.push(
			JSON.stringify({
				type: 'user',
				timestamp: `2026-08-26T00:00:${String(i % 60).padStart(2, '0')}.000Z`,
				message: { role: 'user', content: `question ${i}${filler}` },
			}),
		)
		lines.push(
			JSON.stringify({
				type: 'assistant',
				timestamp: `2026-08-26T00:00:${String(i % 60).padStart(2, '0')}.500Z`,
				message: {
					role: 'assistant',
					content: [
						{ type: 'text', text: `answer ${i}${filler}` },
						{ type: 'tool_use', name: 'Read', input: { file_path: `/tmp/guildhall-fixture/file${i}.ts` } },
					],
				},
			}),
		)
	}
	fs.writeFileSync(path.join(DIR, `${ID}.jsonl`), lines.join('\n') + '\n')
	return n
}

/** Page all the way back, returning every entry oldest-first. */
function readAll() {
	const all: { text: string; kind: string }[] = []
	let before: number | undefined
	let guard = 0
	for (;;) {
		const page = historyPage(ID, before)
		assert.ok(page, 'no page')
		all.unshift(...page.entries.map((e) => ({ text: e.text, kind: e.kind })))
		if (page.cursor === null) break
		assert.ok(++guard < 500, 'paging did not reach the beginning')
		assert.notEqual(page.cursor, before, 'cursor did not move — this would loop forever')
		before = page.cursor
	}
	return all
}

test('a page comes back newest last, with each block flattened to its own entry', () => {
	write(3)
	const page = historyPage(ID)
	assert.ok(page)
	// user question, assistant answer, assistant tool call — per turn, in file order
	assert.deepEqual(
		page.entries.map((e) => `${e.role}/${e.kind}`),
		['user/text', 'assistant/text', 'assistant/tool', 'user/text', 'assistant/text', 'assistant/tool', 'user/text', 'assistant/text', 'assistant/tool'],
	)
	assert.equal(page.entries[0]!.text, 'question 0')
	assert.equal(page.entries.at(-1)!.tool, 'Read')
	// the tool's subject is what the terminal shows in `⏺ Read(...)`
	assert.match(page.entries.at(-1)!.text, /file2\.ts$/)
})

test('paging back across chunk boundaries loses nothing and duplicates nothing', () => {
	// Padded so the file is comfortably larger than the 256KB read chunk, which is the
	// only way the partial-line handling is exercised at all.
	const turns = write(400, 700)
	const file = path.join(DIR, `${ID}.jsonl`)
	assert.ok(fs.statSync(file).size > 256 * 1024, 'fixture is too small to cross a chunk boundary')

	const all = readAll()
	// three entries per turn, all present, in order, exactly once
	assert.equal(all.length, turns * 3, `expected ${turns * 3} entries, got ${all.length}`)
	for (let i = 0; i < turns; i++) {
		assert.match(all[i * 3]!.text, new RegExp(`^question ${i}( |$)`), `turn ${i} question missing or out of order`)
		assert.match(all[i * 3 + 1]!.text, new RegExp(`^answer ${i}( |$)`), `turn ${i} answer missing or out of order`)
		assert.equal(all[i * 3 + 2]!.kind, 'tool')
	}
})

test('a line longer than a read chunk is read through, not stopped at', () => {
	// Reported as "why is the history so short": a screenshot in the conversation makes one
	// line far longer than the 256KB chunk, and paging stalled in front of it for good — the
	// same cursor back with an empty page, forever. A real 538MB transcript had 485 such
	// lines and the history ended three screens up. One line here is also bigger than the
	// 4MB walk limit, which must not wedge the cursor either.
	const turns = write(60, (i) => (i === 30 ? 5 * 1024 * 1024 : i % 7 === 0 ? 700 * 1024 : 300))
	const all = readAll()
	assert.equal(all.length, turns * 3, `expected ${turns * 3} entries, got ${all.length}`)
	for (let i = 0; i < turns; i++) {
		assert.match(all[i * 3]!.text, new RegExp(`^question ${i}( |$)`), `turn ${i} question missing or out of order`)
		assert.match(all[i * 3 + 1]!.text, new RegExp(`^answer ${i}( |$)`), `turn ${i} answer missing or out of order`)
	}
})

test('a half-written last line is skipped rather than throwing', () => {
	// The live session is appending while this reads, so the tail is routinely a
	// fragment of JSON.
	write(2)
	fs.appendFileSync(path.join(DIR, `${ID}.jsonl`), '{"type":"assistant","message":{"rol')
	const page = historyPage(ID)
	assert.ok(page, 'a torn final line took the whole page down')
	assert.equal(page.entries.at(-1)!.kind, 'tool')
})

test('a session with no transcript on disk is null, not an empty conversation', () => {
	// These are different answers and the view says different things about them:
	// nothing to show, versus a session whose history this machine does not have.
	assert.equal(historyPage('cccccccc-9999-8888-7777-dddddddddddd'), null)
})

test('a cursor past the end of the file is clamped rather than read off the end', () => {
	write(2)
	const page = historyPage(ID, 1 << 30)
	assert.ok(page)
	assert.ok(page.entries.length > 0, 'an over-large cursor returned nothing')
})

test('a result carries the id of the call it answers, and says when it failed', () => {
	// The view folds each result under its call and marks a run that went wrong. Both
	// need these fields: pairing by POSITION would put a result under the wrong call
	// the first time this file interleaves them, and a failure with no output would
	// otherwise vanish entirely.
	fs.mkdirSync(DIR, { recursive: true })
	fs.writeFileSync(
		path.join(DIR, `${ID}.jsonl`),
		[
			JSON.stringify({
				type: 'assistant',
				timestamp: '2026-08-26T00:00:00.000Z',
				message: { role: 'assistant', content: [{ type: 'tool_use', id: 'call_a', name: 'Bash', input: { command: 'ls' } }] },
			}),
			JSON.stringify({
				type: 'user',
				timestamp: '2026-08-26T00:00:01.000Z',
				message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'call_a', content: 'one\ntwo' }] },
			}),
			JSON.stringify({
				type: 'assistant',
				timestamp: '2026-08-26T00:00:02.000Z',
				message: { role: 'assistant', content: [{ type: 'tool_use', id: 'call_b', name: 'Bash', input: { command: 'nope' } }] },
			}),
			// A failure that printed NOTHING. Kept anyway, or the run summary undercounts.
			JSON.stringify({
				type: 'user',
				timestamp: '2026-08-26T00:00:03.000Z',
				message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'call_b', content: '', is_error: true }] },
			}),
		].join('\n') + '\n',
	)
	const page = historyPage(ID)
	assert.ok(page)
	const calls = page.entries.filter((e) => e.kind === 'tool')
	const results = page.entries.filter((e) => e.kind === 'result')
	assert.deepEqual(
		calls.map((c) => c.id),
		['call_a', 'call_b'],
		'a tool call did not carry its id',
	)
	assert.deepEqual(
		results.map((r) => r.for),
		['call_a', 'call_b'],
		'a result did not name the call it answers',
	)
	assert.equal(results[0]!.error, undefined, 'a successful result was marked as an error')
	assert.equal(results[1]!.error, true, 'a failed result was not marked')
	assert.equal(results[1]!.text, '', 'an empty failure should still be an entry, with no text')
})

test('an edit carries the change, not just the receipt', () => {
	// What a tool RETURNS for an edit is a confirmation — "the file has been updated".
	// The code is in what was SENT. Reading only the result is why expanding an edit
	// showed a filename and nothing else.
	fs.mkdirSync(DIR, { recursive: true })
	fs.writeFileSync(
		path.join(DIR, `${ID}.jsonl`),
		[
			JSON.stringify({
				type: 'assistant',
				timestamp: '2026-08-27T00:00:00.000Z',
				message: {
					role: 'assistant',
					content: [
						{
							type: 'tool_use',
							id: 'edit_1',
							name: 'Edit',
							input: { file_path: '/tmp/guildhall-fixture/flows.ts', old_string: 'const limit = 10', new_string: 'const limit = 25' },
						},
					],
				},
			}),
			JSON.stringify({
				type: 'assistant',
				timestamp: '2026-08-27T00:00:01.000Z',
				message: {
					role: 'assistant',
					content: [{ type: 'tool_use', id: 'write_1', name: 'Write', input: { file_path: '/tmp/guildhall-fixture/new.ts', content: 'export const x = 1' } }],
				},
			}),
			JSON.stringify({
				type: 'assistant',
				timestamp: '2026-08-27T00:00:02.000Z',
				message: { role: 'assistant', content: [{ type: 'tool_use', id: 'read_1', name: 'Read', input: { file_path: '/tmp/guildhall-fixture/flows.ts' } }] },
			}),
		].join('\n') + '\n',
	)
	const calls = historyPage(ID)!.entries.filter((e) => e.kind === 'tool')
	const [edit, write, read] = calls
	assert.equal(edit!.before, 'const limit = 10', 'the removed text was dropped')
	assert.equal(edit!.after, 'const limit = 25', 'the added text was dropped')
	// A Write replaces everything, so claiming a "before" would imply a removal that
	// did not happen.
	assert.equal(write!.before, undefined, 'a Write reported something as removed')
	assert.equal(write!.after, 'export const x = 1')
	// A Read changes nothing and must carry no diff at all.
	assert.equal(read!.before, undefined)
	assert.equal(read!.after, undefined)
	// The subject line is still the file, which is what the collapsed row shows.
	assert.match(edit!.text, /flows\.ts$/)
})

test('a huge edit is clipped rather than sent whole', () => {
	// These ride along with the page rather than being fetched on demand, so one
	// enormous edit must not become the page.
	fs.mkdirSync(DIR, { recursive: true })
	const huge = 'x'.repeat(20_000)
	fs.writeFileSync(
		path.join(DIR, `${ID}.jsonl`),
		JSON.stringify({
			type: 'assistant',
			timestamp: '2026-08-27T00:00:00.000Z',
			message: { role: 'assistant', content: [{ type: 'tool_use', id: 'e', name: 'Edit', input: { file_path: '/tmp/f.ts', old_string: huge, new_string: huge } }] },
		}) + '\n',
	)
	const call = historyPage(ID)!.entries.find((e) => e.kind === 'tool')!
	assert.ok(call.before!.length < 2_000, `before was ${call.before!.length} characters`)
	assert.ok(call.after!.length < 3_000, `after was ${call.after!.length} characters`)
	// and it says so, rather than silently ending mid-line
	assert.match(call.after!, /more characters$/)
})

test('pictures in the conversation are entries that fetch the exact image, and nothing else', () => {
	// One you pasted, then one a Read answered with — the two shapes a transcript holds.
	const pasted = Buffer.from('TEST-ONLY pasted picture bytes')
	const read = Buffer.from('TEST-ONLY read picture bytes')
	const lines = [
		JSON.stringify({ type: 'user', timestamp: '2026-10-17T00:00:00.000Z', message: { role: 'user', content: [{ type: 'image', source: { type: 'base64', media_type: 'image/png', data: pasted.toString('base64') } }, { type: 'text', text: 'look at this' }] } }),
		JSON.stringify({ type: 'assistant', timestamp: '2026-10-17T00:00:01.000Z', message: { role: 'assistant', content: [{ type: 'tool_use', id: 'toolu_TEST', name: 'Read', input: { file_path: '/tmp/guildhall-fixture/w.jpg' } }] } }),
		JSON.stringify({ type: 'user', timestamp: '2026-10-17T00:00:02.000Z', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'toolu_TEST', content: [{ type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: read.toString('base64') } }] }] } }),
		JSON.stringify({ type: 'user', timestamp: '2026-10-17T00:00:03.000Z', message: { role: 'user', content: [{ type: 'image', source: { type: 'base64', media_type: 'text/html', data: Buffer.from('<b>TEST-ONLY</b>').toString('base64') } }] } }),
	]
	fs.mkdirSync(DIR, { recursive: true })
	fs.writeFileSync(path.join(DIR, `${ID}.jsonl`), lines.join('\n') + '\n')
	const pics = historyPage(ID)!.entries.filter((e) => e.kind === 'image')
	assert.equal(pics.length, 3)
	// Pasted has no `for`; the one a Read returned names its call, so it goes under it.
	assert.equal(pics[0]!.for, undefined)
	assert.equal(pics[1]!.for, 'toolu_TEST')
	assert.deepEqual(imageAt(ID, pics[0]!.image!), { bytes: pasted, type: 'image/png' })
	assert.deepEqual(imageAt(ID, pics[1]!.image!), { bytes: read, type: 'image/jpeg' })
	// A media type that is not an image is never served as one.
	assert.equal(imageAt(ID, pics[2]!.image!), null)
	// Aimed into the middle of a line, past its images, past the file, or malformed.
	const second = pics[1]!.image!.split(':')[0]!
	for (const ref of [`${Number(second) + 5}:0`, `${second}:1`, '999999999:0', 'x', '-1:0', '']) {
		assert.equal(imageAt(ID, ref), null, `${JSON.stringify(ref)} was served`)
	}
	assert.equal(imageAt('no-such-session', pics[0]!.image!), null)
})

test('an open history picks up what is written after it, including a line half-written when it looked', () => {
	// The history used to be read once on opening, so anything said while it was open
	// never appeared. A line still being written must not be skipped past either: the
	// view resumes from where the last COMPLETE line ended, not from the file's size.
	const said = (i: number) => JSON.stringify({ type: 'user', timestamp: '2026-10-17T00:00:00.000Z', message: { role: 'user', content: `TEST-ONLY message ${i}` } })
	const file = path.join(DIR, `${ID}.jsonl`)
	fs.mkdirSync(DIR, { recursive: true })
	const full = said(2)
	fs.writeFileSync(file, `${said(0)}\n${said(1)}\n${full.slice(0, 20)}`)
	const page = historyPage(ID)!
	assert.deepEqual(page.entries.map((e) => e.text), ['TEST-ONLY message 0', 'TEST-ONLY message 1'])
	// Nothing new yet, and the half line is not offered.
	assert.deepEqual(historyAfter(ID, page.end!), { entries: [], end: page.end })
	// It finishes, and another arrives.
	fs.writeFileSync(file, `${said(0)}\n${said(1)}\n${full}\n${said(3)}\n`)
	const next = historyAfter(ID, page.end!)
	assert.ok(next && 'entries' in next)
	assert.deepEqual(next.entries.map((e) => e.text), ['TEST-ONLY message 2', 'TEST-ONLY message 3'])
	assert.deepEqual(historyAfter(ID, next.end), { entries: [], end: next.end })
	// The file replaced by a shorter one: start over rather than read from nowhere.
	assert.deepEqual(historyAfter(ID, next.end + 10_000), { reset: true })
})
