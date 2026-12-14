/**
 * Typing a password at a terminal: Enter saves it. It used to wait for end-of-input, so
 * Enter did nothing and closing the window lost it (B-18).
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import { lineEditor } from './secret.ts'

test('Enter ends the line, wherever it falls in a chunk', () => {
	const feed = lineEditor()
	assert.equal(feed('TEST-ONLY-'), undefined)
	assert.equal(feed('phrase\rtrailing'), 'TEST-ONLY-phrase')
})

test('backspace edits, Ctrl-C and Esc cancel', () => {
	const a = lineEditor()
	assert.equal(a('abcx\x7f\r'), 'abc')
	assert.equal(lineEditor()('abc\x03'), null)
	assert.equal(lineEditor()('\x1b'), null)
})
