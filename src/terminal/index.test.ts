/**
 * Which terminal hosts are on. The default decides where a person's new tabs open, so it
 * must not move under someone who has always used cmux on the Mac.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import { enabled } from './index.ts'

const names = (list: string | undefined, platform: string) => enabled(list, platform).map((h) => h.name)

test('the Mac keeps cmux first and finds herdr too; elsewhere it is herdr alone', () => {
	assert.deepEqual(names(undefined, 'darwin'), ['cmux', 'herdr'])
	assert.deepEqual(names(undefined, 'win32'), ['herdr'])
	assert.deepEqual(names(undefined, 'linux'), ['herdr'])
})

test('GUILDHALL_TERMINALS picks the hosts and their order, once each', () => {
	assert.deepEqual(names('herdr,cmux', 'darwin'), ['herdr', 'cmux'])
	assert.deepEqual(names(' cmux , cmux ', 'darwin'), ['cmux'])
})

test('a list naming nothing known falls back to the default rather than to no host', () => {
	assert.deepEqual(names('', 'win32'), ['herdr'])
	assert.deepEqual(names('tmux', 'darwin'), ['cmux', 'herdr'])
})
