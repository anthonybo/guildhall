/**
 * Sessions waiting to start: a live `claude` with a key file and no registry entry.
 *
 * The risk in each direction: missing one hides a session that needs answering (the bug
 * this exists for), and inventing one out of a stale key puts a row on screen for a pid
 * that now belongs to postgres — which is what two of three stale keys on the machine
 * this was written on pointed at.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { idleShell, startingSessions } from './starting.ts'

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-starting-'))
const key = (pid: number, ageMs = 60_000) => {
	const f = path.join(dir, `${pid}.${'ab'.repeat(32)}.key`)
	fs.writeFileSync(f, 'TEST-ONLY-key')
	const t = new Date(Date.now() - ageMs)
	fs.utimesSync(f, t, t)
}

test('a registered session, a dead pid, and a pid that is not claude are none of them waiting', () => {
	// Registered: has its json.
	key(process.ppid)
	fs.writeFileSync(path.join(dir, `${process.ppid}.json`), '{}')
	// Dead: no such process.
	key(2 ** 22 - 3)
	// Alive but not claude: this test runner, under a stale key.
	key(process.pid)
	assert.deepEqual(startingSessions(dir), [])
})

test('a key younger than the grace period is not judged yet', () => {
	// A normal start registers right after writing its key; it must never flash up as stuck.
	const d = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-starting-young-'))
	fs.writeFileSync(path.join(d, `${process.pid}.${'cd'.repeat(32)}.key`), 'TEST-ONLY-key')
	assert.deepEqual(startingSessions(d), [])
})

test('only a terminal name reaches ps', () => {
	assert.equal(idleShell('ttys3; rm -rf /'), false)
	assert.equal(idleShell(''), false)
	assert.equal(idleShell('??'), false)
})
