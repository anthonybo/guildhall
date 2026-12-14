import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { chosenTitle, digestOf, emptyDigest, entriesOf, fold, resetQwenTranscripts, since, subfolder, titleInfo, titleOf, transcriptOf, WALK_GAP_MS, workOf } from './transcript.ts'

/**
 * Every record here is invented. The shapes are what Qwen Code 0.29–0.30 writes; the words
 * are not anybody's work.
 */
const user = (text: string, extra: Record<string, unknown> = {}) => ({ type: 'user', provenance: 'real_user', timestamp: '2026-08-20T10:00:00.000Z', message: { role: 'user', parts: [{ text }] }, ...extra })
const said = (parts: unknown[], extra: Record<string, unknown> = {}) => ({ type: 'assistant', timestamp: '2026-08-20T10:00:05.000Z', message: { role: 'model', parts }, ...extra })
const call = (id: string, name: string, args: Record<string, unknown>) => ({ functionCall: { id, name, args } })
const result = (id: string, status: string, shown: string) => ({
	type: 'tool_result',
	timestamp: '2026-08-20T10:00:06.000Z',
	message: { role: 'user', parts: [{ functionResponse: { id, name: 'x', response: {} } }] },
	toolCallResult: { callId: id, status, resultDisplay: shown },
})
const request = (executionId: string, phase: string) => ({ type: 'system', subtype: 'ui_telemetry', timestamp: '2026-08-20T10:00:02.000Z', systemPayload: { uiEvent: { kind: 'request', executionId, phase, 'event.name': 'request_lifecycle' } } })

const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-qwen-t-'))

test('your prompts are counted as turns; the model and tools are not', () => {
	const d = emptyDigest()
	for (const r of [user('one'), said([{ text: 'ok' }]), result('c1', 'success', 'done'), user('two'), { ...user('note'), provenance: 'system' }]) fold(d, r)
	assert.equal(d.turns, 2)
})

test('the newest thing the model said is kept, and its thinking is not it', () => {
	const d = emptyDigest()
	fold(d, said([{ text: 'first answer' }]))
	fold(d, said([{ text: 'pondering privately', thought: true }]))
	assert.equal(d.text, 'first answer')
	fold(d, said([{ text: 'second answer' }]))
	assert.equal(d.text, 'second answer')
})

test('a call stays pending until its result arrives, matched by id', () => {
	const d = emptyDigest()
	fold(d, said([call('c1', 'run_shell_command', { command: 'echo hi' }), call('c2', 'read_file', { file_path: 'a.txt' })]))
	assert.deepEqual([...d.pending.values()], ['run_shell_command', 'read_file'])
	fold(d, result('c1', 'success', 'hi'))
	assert.deepEqual([...d.pending.keys()], ['c2'])
})

test('a request is open from started to ended, and a finished turn closes whatever was left', () => {
	const d = emptyDigest()
	fold(d, request('e1', 'started'))
	assert.equal(d.open.size, 1)
	fold(d, request('e1', 'ended'))
	assert.equal(d.open.size, 0)
	fold(d, request('e2', 'started'))
	fold(d, { type: 'system', subtype: 'turn_result', systemPayload: { state: 'completed' } })
	assert.equal(d.open.size, 0)
})

test("Qwen's own housekeeping after a turn is not the session working, and its prompt size is not the session's", () => {
	// The shape measured live: the turn ends, then the memory extractor runs as a subagent
	// while the screen already shows the idle composer.
	const bg = (executionId: string, phase: string) => ({ type: 'system', subtype: 'ui_telemetry', systemPayload: { uiEvent: { kind: 'request', executionId, phase, subagentId: 'managed-auto-memory-extractor-6c05', 'event.name': 'request_lifecycle' } } })
	const response = (execution_id: string, input_token_count: number) => ({ type: 'system', subtype: 'ui_telemetry', systemPayload: { uiEvent: { 'event.name': 'qwen-code.api_response', execution_id, input_token_count } } })
	const d = emptyDigest()
	fold(d, request('turn', 'started'))
	fold(d, request('turn', 'ended'))
	fold(d, response('turn', 10583))
	fold(d, bg('mem1', 'started'))
	assert.equal(d.open.size, 0, 'housekeeping counted as an open request')
	fold(d, response('mem1', 6566))
	assert.equal(d.ctxUsed, 10583, "housekeeping's prompt taken for the session's context")
	assert.equal(d.background.size, 0, 'a finished housekeeping request is still held')
})

test('a turn that ended in an error is failed until you send another prompt', () => {
	const d = emptyDigest()
	fold(d, { type: 'system', subtype: 'turn_result', systemPayload: { state: 'error' } })
	assert.equal(d.failed, true)
	fold(d, user('try again'))
	assert.equal(d.failed, false)
})

test('how full the context is comes from the newest reply', () => {
	const d = emptyDigest()
	fold(d, said([{ text: 'a' }], { usageMetadata: { promptTokenCount: 1200 } }))
	assert.equal(d.ctxUsed, 1200)
	fold(d, { type: 'system', subtype: 'ui_telemetry', systemPayload: { uiEvent: { 'event.name': 'qwen-code.api_response', input_token_count: 3400 } } })
	assert.equal(d.ctxUsed, 3400)
})

test('a transcript is read incrementally, and a half-written last line waits for the next look', () => {
	resetQwenTranscripts()
	const file = path.join(tmp(), 's.jsonl')
	fs.writeFileSync(file, JSON.stringify(user('one')) + '\n' + JSON.stringify(user('two')).slice(0, 20))
	assert.equal(digestOf(file)!.turns, 1)
	fs.writeFileSync(file, JSON.stringify(user('one')) + '\n' + JSON.stringify(user('two')) + '\n')
	assert.equal(digestOf(file)!.turns, 2)
	fs.appendFileSync(file, JSON.stringify(user('three')) + '\n')
	assert.equal(digestOf(file)!.turns, 3)
})

test('a transcript that shrank was replaced and is read again from the start', () => {
	resetQwenTranscripts()
	const file = path.join(tmp(), 's.jsonl')
	fs.writeFileSync(file, [user('a'), user('b'), user('c')].map((r) => JSON.stringify(r)).join('\n') + '\n')
	assert.equal(digestOf(file)!.turns, 3)
	fs.writeFileSync(file, JSON.stringify(user('x')) + '\n')
	assert.equal(digestOf(file)!.turns, 1)
})

test('the transcript is found under any project directory, but not the ledger beside it', () => {
	resetQwenTranscripts()
	const home = tmp()
	const chats = path.join(home, 'projects', 'c--work-example-ab12cd', 'chats')
	fs.mkdirSync(chats, { recursive: true })
	fs.writeFileSync(path.join(chats, 'id-1.jsonl'), '')
	fs.writeFileSync(path.join(chats, 'id-2.ledger.jsonl'), '')
	assert.equal(transcriptOf(home, 'id-1', 0), path.join(chats, 'id-1.jsonl'))
	assert.equal(transcriptOf(home, 'id-2.ledger', WALK_GAP_MS * 2), null)
})

test('an id not found is looked for again only after the gap, not on every poll', () => {
	resetQwenTranscripts()
	const home = tmp()
	const chats = path.join(home, 'projects', 'p', 'chats')
	fs.mkdirSync(chats, { recursive: true })
	assert.equal(transcriptOf(home, 'late', 0), null)
	fs.writeFileSync(path.join(chats, 'late.jsonl'), '')
	assert.equal(transcriptOf(home, 'late', WALK_GAP_MS - 1), null)
	assert.equal(transcriptOf(home, 'late', WALK_GAP_MS), path.join(chats, 'late.jsonl'))
})

test('the title is the one Qwen Code wrote beside the transcript', () => {
	const dir = tmp()
	const file = path.join(dir, 'id.jsonl')
	fs.writeFileSync(path.join(dir, 'id.title.json'), JSON.stringify({ version: 1, displayName: ' Make a small example ', source: 'prompt' }))
	assert.equal(titleOf(file), 'Make a small example')
	assert.equal(titleOf(path.join(dir, 'other.jsonl')), '')
})

test('history: your words carry their line, and a message sent mid-turn is marked queued', () => {
	assert.deepEqual(entriesOf(user('hello there'), 40), [{ at: '2026-08-20T10:00:00.000Z', role: 'user', kind: 'text', text: 'hello there', line: 40 }])
	const mid = entriesOf(user('also this', { subtype: 'mid_turn_user_message' }), 90)
	assert.equal(mid[0]!.queued, true)
	assert.deepEqual(entriesOf({ ...user('hidden'), provenance: 'system' }, 1), [])
})

test('history: thinking, prose and a tool call with the change it made', () => {
	const out = entriesOf(said([{ text: 'consider', thought: true }, { text: 'Here it is.' }, call('c9', 'edit', { file_path: 'a.py', old_string: 'x = 1', new_string: 'x = 2' })]))
	assert.deepEqual(
		out.map((e) => [e.kind, e.text]),
		[
			['thinking', 'consider'],
			['text', 'Here it is.'],
			['tool', 'a.py'],
		],
	)
	assert.deepEqual({ tool: out[2]!.tool, id: out[2]!.id, before: out[2]!.before, after: out[2]!.after }, { tool: 'edit', id: 'c9', before: 'x = 1', after: 'x = 2' })
	assert.equal(entriesOf(said([call('c8', 'write_file', { file_path: 'b.txt', content: 'new file' })]))[0]!.after, 'new file')
	assert.equal(entriesOf(said([call('c7', 'run_shell_command', { command: 'ls' })]))[0]!.text, 'ls')
})

test('history: a result folds under its call, and a failure is marked even with nothing shown', () => {
	assert.deepEqual(entriesOf(result('c9', 'success', 'Updated a.py')), [{ at: '2026-08-20T10:00:06.000Z', role: 'user', kind: 'result', text: 'Updated a.py', for: 'c9' }])
	const bad = entriesOf(result('c3', 'error', ''))
	assert.equal(bad[0]!.error, true)
	assert.equal(bad[0]!.for, 'c3')
	assert.deepEqual(entriesOf(result('c4', 'success', '')), [])
	assert.deepEqual(entriesOf(request('e', 'started')), [])
})

test('history: a result whose display is an object still shows its words (Qwen Code 0.30)', () => {
	// The two shapes measured live: a shell result object, and a file diff whose words are
	// only in what the tool told the model.
	const shell = { ...result('c5', 'success', ''), toolCallResult: { callId: 'c5', status: 'success', resultDisplay: { type: 'shell_result', exitCode: 0, output: 'hello' } } }
	assert.equal(entriesOf(shell)[0]!.text, 'hello')
	const diff = {
		type: 'tool_result',
		message: { parts: [{ functionResponse: { id: 'c6', name: 'write_file', response: { output: 'Successfully created and wrote to new file: a.txt.' } } }] },
		toolCallResult: { callId: 'c6', status: 'success', resultDisplay: { fileDiff: '+hi', fileName: 'a.txt' } },
	}
	assert.equal(entriesOf(diff)[0]!.text, 'Successfully created and wrote to new file: a.txt.')
	const failed = { type: 'tool_result', message: { parts: [{ functionResponse: { id: 'c7', name: 'read_file', response: { error: 'File not found: b.txt' } } }] }, toolCallResult: { callId: 'c7', status: 'error', resultDisplay: {} } }
	assert.deepEqual([entriesOf(failed)[0]!.text, entriesOf(failed)[0]!.error], ['File not found: b.txt', true])
})

test('a write is counted under the subfolder of the session folder it went to', () => {
	assert.equal(subfolder('C:\\Users\\me', 'C:\\Users\\me\\poe2-memory-bot\\poe2mem\\bot.py'), 'poe2-memory-bot')
	assert.equal(subfolder('C:\\Users\\me', 'c:\\users\\me\\Proj\\a.py'), 'Proj', 'drive paths compare without case')
	assert.equal(subfolder('/home/me', '/home/me/site/index.html'), 'site')
	assert.equal(subfolder('C:\\Users\\me', 'C:\\Users\\me\\notes.txt'), undefined, 'a file in the folder itself names nothing')
	assert.equal(subfolder('C:\\Users\\me', 'D:\\elsewhere\\x\\y.py'), undefined)
	assert.equal(subfolder('C:\\Users\\me', 'C:\\Users\\me\\.qwen\\memories\\x.md'), undefined, 'a dot folder is housekeeping, not work')
	assert.equal(subfolder('C:\\Users\\me', 'C:\\Users\\meet\\x\\y.py'), undefined, 'a sibling that shares a prefix is not under it')
})

test("the work folder is where most of the session's writes went, and reading does not count", () => {
	const d = emptyDigest()
	const at = (name: string, file_path: string) => said([call(name + file_path, name, { file_path })], { cwd: 'C:\\Users\\me' })
	for (const r of [at('write_file', 'C:\\Users\\me\\bot\\a.py'), at('edit', 'C:\\Users\\me\\bot\\b.py'), at('write_file', 'C:\\Users\\me\\other\\c.py'), at('read_file', 'C:\\Users\\me\\other\\d.py'), at('read_file', 'C:\\Users\\me\\other\\e.py')]) fold(d, r)
	assert.equal(workOf(d), 'bot')
	assert.equal(workOf(emptyDigest()), undefined)
})

test('a title Qwen Code recorded is told apart from the opening line standing in for one', () => {
	assert.equal(chosenTitle({ text: 'Poe memory bot', source: 'user' }), 'Poe memory bot')
	assert.equal(chosenTitle({ text: 'Poe memory bot', source: 'auto' }), 'Poe memory bot')
	assert.equal(chosenTitle({ text: 'Hello we started creating', source: 'prompt' }), '')
	assert.equal(chosenTitle({ text: 'No source given', source: '' }), '')
})

test('the title file is re-read when it changes, and a missing or unreadable one is no title', () => {
	resetQwenTranscripts()
	const dir = tmp()
	const file = path.join(dir, 'id.jsonl')
	const side = path.join(dir, 'id.title.json')
	assert.deepEqual(titleInfo(file), { text: '', source: '' })
	fs.writeFileSync(side, JSON.stringify({ displayName: 'Opening line', source: 'prompt' }))
	assert.deepEqual(titleInfo(file), { text: 'Opening line', source: 'prompt' })
	fs.writeFileSync(side, JSON.stringify({ displayName: 'Poe memory bot', source: 'user' }))
	const later = new Date(Date.now() + 5000)
	fs.utimesSync(side, later, later)
	assert.deepEqual(titleInfo(file), { text: 'Poe memory bot', source: 'user' })
	fs.writeFileSync(side, '{not json')
	const latest = new Date(Date.now() + 10000)
	fs.utimesSync(side, latest, latest)
	assert.deepEqual(titleInfo(file), { text: '', source: '' })
})

test('an unchanged title file is not read again', () => {
	resetQwenTranscripts()
	const dir = tmp()
	const file = path.join(dir, 'id.jsonl')
	const side = path.join(dir, 'id.title.json')
	fs.writeFileSync(side, JSON.stringify({ displayName: 'First', source: 'user' }))
	const when = new Date(Date.now() - 60000)
	fs.utimesSync(side, when, when)
	assert.equal(titleInfo(file).text, 'First')
	// Same modification time, different words: only a re-read could see them.
	fs.writeFileSync(side, JSON.stringify({ displayName: 'Second', source: 'user' }))
	fs.utimesSync(side, when, when)
	assert.equal(titleInfo(file).text, 'First')
})

test('a call or request made before the current process started is not counted as running', () => {
	// Measured: a Qwen Code killed mid-command and resumed left that call with no result for good.
	const d = emptyDigest()
	fold(d, said([call('old', 'run_shell_command', { command: 'app.exe &' })], { timestamp: '2026-08-20T10:00:00.000Z' }))
	fold(d, { ...request('old-req', 'started'), timestamp: '2026-08-20T10:00:00.000Z' })
	fold(d, said([call('new', 'read_file', { file_path: 'a' })], { timestamp: '2026-08-20T10:05:00.000Z' }))
	const restart = Date.parse('2026-08-20T10:04:00.000Z')
	const live = since(d, restart)
	assert.deepEqual([...live.pending.keys()], ['new'])
	assert.equal(live.open.size, 0)
	assert.deepEqual([...d.pending.keys()], ['old', 'new'], 'the digest itself is left whole')
})

test("a call's time is forgotten once its result arrives, and an untimed call is kept", () => {
	const d = emptyDigest()
	fold(d, said([call('c1', 'edit', { file_path: 'a' })], { timestamp: '2026-08-20T10:00:00.000Z' }))
	fold(d, result('c1', 'success', 'ok'))
	assert.equal(d.at.size, 0)
	fold(d, { ...said([call('c2', 'edit', { file_path: 'b' })]), timestamp: undefined })
	assert.deepEqual([...since(d, Date.now()).pending.keys()], ['c2'], 'not knowing when is not evidence it ended')
	fold(d, request('e9', 'started'))
	fold(d, { type: 'system', subtype: 'turn_result', systemPayload: { state: 'completed' } })
	assert.equal(d.at.has('e9'), false)
})
