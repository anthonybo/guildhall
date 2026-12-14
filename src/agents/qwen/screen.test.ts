import assert from 'node:assert/strict'
import test from 'node:test'
import { qwenBox, qwenWaiting } from './screen.ts'
import { hasBox, inputBox, settled } from '../../ask.ts'

const R = '─'.repeat(60)
/** Qwen Code 0.30.0's composer as measured in a scratch herdr pane, project name invented. */
const composer = (inside: string) => ['  Tips: You can resume a previous conversation by running qwen --continue or qwen --resume.', `  ${R}`, `  >   ${inside}`, `  ${R.slice(0, 40)} Auto mode (tab to cycle) ──`, '  ➜ example · git:(main) · Local model low'].join('\n')

test('an empty composer is an empty box, read past its placeholder', () => {
	assert.equal(qwenBox(composer('Type your message or @path/to/file')), '')
})

test('what is typed in the composer is the box', () => {
	assert.equal(qwenBox(composer('make the tests pass')), 'make the tests pass')
})

test('two rules with no > line between them are not a Qwen box', () => {
	assert.equal(qwenBox([R, '| a | b |', R].join('\n')), null)
	assert.equal(qwenBox('just output\nmore output'), null)
	// One rule and then a quoted line, as output can print, is not a composer either.
	assert.equal(qwenBox(['some output', R, '> a quoted line', 'more output'].join('\n')), null)
})

test("Claude's box, with ❯, is not taken for Qwen's", () => {
	assert.equal(qwenBox([R, '❯ hello', R].join('\n')), null)
})

test("the send check finds Qwen's box, and still reads Claude's and Codex's first", () => {
	assert.equal(hasBox(composer('Type your message or @path/to/file')), true)
	assert.equal(inputBox(composer('half typed')), 'half typed')
	// Unchanged for the other two: Claude's ❯ box and Codex's › composer.
	assert.equal(inputBox([R, '❯ claude text', R].join('\n')), 'claude text')
	assert.equal(inputBox(['• output', '› codex text', '  gpt · 40% left'].join('\n')), 'codex text   gpt · 40% left')
	// Codex output that happens to print rules around a quoted line is still Codex's
	// composer: Qwen's shape is only tried after the other two have said no.
	assert.equal(inputBox([R, '> quoted in output', R, '› codex text'].join('\n')), 'codex text')
})

test('a tool waiting to be allowed is waiting for you', () => {
	const dialog = ['╭──────────────────────────╮', '│ ? Shell  ls -la           │', '│ Allow execution of: ls?   │', '│ ● 1. Yes, allow once      │', '│   2. Yes, allow always    │', '│   3. No (esc)             │', '╰──────────────────────────╯'].join('\n')
	assert.equal(qwenWaiting(dialog), true)
	assert.equal(qwenWaiting(dialog.replace('Allow execution of: ls?', 'Apply this change?')), true)
})

test('the confirmation spinner line is waiting for you', () => {
	assert.equal(qwenWaiting('  ⠏ Waiting for user confirmation...'), true)
	assert.equal(qwenWaiting('  ⠏ Reading files...'), false)
})

test('a numbered question, or its key hint, is waiting for you', () => {
	assert.equal(qwenWaiting(['Which one?', '❯ 1. The first', '  2. The second'].join('\n')), true)
	assert.equal(qwenWaiting(['Pick', '↑/↓ : move · Enter : choose'].join('\n')), true)
})

test('the folder trust prompt is waiting for you', () => {
	assert.equal(qwenWaiting(['Do you trust this folder?', '● Trust folder (example)', '  Trust parent folder', "  Don't trust (esc)"].join('\n')), true)
})

test('working, and an idle composer, are not waiting for you', () => {
	assert.equal(qwenWaiting('  ⠋ Thinking… (12s · esc to cancel)'), false)
	assert.equal(qwenWaiting(composer('Type your message or @path/to/file')), false)
	// "yes, allow once" alone, in output, is not the dialog.
	assert.equal(qwenWaiting('The docs say: Yes, allow once is the default.'), false)
})

test("after a send, Qwen's suggested next prompt in the box is not taken for the message, so no second Enter submits it", async () => {
	// Measured live on 0.30.0: once a turn ends, Qwen draws a suggested next prompt inside
	// the composer ("> now write a python script that …"). The send check presses Enter
	// only while the box holds THIS message, so the suggestion must never be pressed.
	const body = 'run the tests'
	const screens = [composer(body), composer('now write a python script that reads a file')]
	const typed: string[] = []
	const io = {
		input: async (_p: unknown, t: string) => (typed.push(t), { ok: true as const, text: '' }),
		read: async () => ({ ok: true as const, text: screens.shift() ?? composer('now write a python script that reads a file') }),
		wait: async () => {},
	}
	const r = await settled({ host: 'herdr', workspace: 'w1', surface: 'w1:p6' }, body, io)
	assert.equal(r.ok, true)
	assert.deepEqual(typed, ['\r'], 'pressed Enter on the suggestion, which would have sent it')
})
