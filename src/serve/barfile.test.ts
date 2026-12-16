/**
 * The Windows tray's snapshot file: written on change and on a heartbeat, never half.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { HEARTBEAT, meaning, resetBar, writeBar } from './barfile.ts'

const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-bar-')), 'bar.json')
const payload = (at: number, stale: number, state = 'working') => JSON.stringify({ sessions: [{ id: 'a', state, stale }], at })

test('written when what it says changes, not when only its clock moves', () => {
	resetBar()
	assert.equal(writeBar(payload(1000, 5), 1000, file), true)
	assert.equal(writeBar(payload(3000, 2005), 3000, file), false, 'at and stale move every tick on their own')
	assert.equal(writeBar(payload(5000, 4005, 'needs'), 5000, file), true)
	assert.equal(JSON.parse(fs.readFileSync(file, 'utf8')).sessions[0].state, 'needs')
})

test('rewritten at least every heartbeat, so the tray can tell guildhall is still running', () => {
	resetBar()
	writeBar(payload(0, 0), 0, file)
	assert.equal(writeBar(payload(1, 1), HEARTBEAT - 1, file), false)
	assert.equal(writeBar(payload(2, 2), HEARTBEAT, file), true)
})

test('nothing is left beside it, and meaning ignores only the moving parts', () => {
	resetBar()
	writeBar(payload(1, 1), 1, file)
	assert.deepEqual(fs.readdirSync(path.dirname(file)), ['bar.json'])
	assert.equal(meaning(payload(1, 1)), meaning(payload(99, 99)))
	assert.notEqual(meaning(payload(1, 1)), meaning(payload(1, 1, 'done')))
})
