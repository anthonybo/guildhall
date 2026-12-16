/**
 * Who counts as a newer guildhall: started later, still running, and still refreshing its
 * entry. See serve/succession.ts (B-27).
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { spawnSync } from 'node:child_process'
import { enlist, leave, newerRunning } from './succession.ts'

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-answerers-'))
const STALE = 90_000
const now = 1_000_000_000
/** This test pretends to be a guildhall that started at `now - 1000`, under a pid nothing uses. */
const me = { pid: 2_000_000_001, at: now - 1000 }
const live = process.pid
const put = (pid: number, at: number, beat = now) => fs.writeFileSync(path.join(dir, `${pid}.json`), JSON.stringify({ pid, at, beat }))
const clear = () => {
	for (const n of fs.readdirSync(dir)) fs.rmSync(path.join(dir, n))
}

test('a live guildhall that started later is newer; one that started earlier is not', () => {
	clear()
	put(live, now)
	assert.equal(newerRunning(STALE, now, dir, me), true)
	clear()
	put(live, now - 5000)
	assert.equal(newerRunning(STALE, now, dir, me), false)
})

test('an entry not refreshed, or whose process is gone, counts for nothing and is removed', () => {
	clear()
	put(live, now, now - STALE - 1)
	assert.equal(newerRunning(STALE, now, dir, me), false, 'a pid reused by something else would block the election forever')
	assert.equal(fs.existsSync(path.join(dir, `${live}.json`)), false)
	const gone = spawnSync(process.execPath, ['-e', '0']).pid!
	put(gone, now)
	assert.equal(newerRunning(STALE, now, dir, me), false)
	assert.equal(fs.existsSync(path.join(dir, `${gone}.json`)), false)
})

test('a tie goes to the higher pid, so two guildhalls never both defer', () => {
	clear()
	put(live, me.at)
	assert.equal(newerRunning(STALE, now, dir, { pid: live - 1, at: me.at }), true)
	assert.equal(newerRunning(STALE, now, dir, { pid: live + 1, at: me.at }), false)
})

test('enlist writes this process and leave removes it', () => {
	clear()
	enlist(now, dir, me)
	assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir, `${me.pid}.json`), 'utf8')), { pid: me.pid, at: me.at, beat: now })
	assert.equal(newerRunning(STALE, now, dir, me), false, 'its own entry is not a rival')
	leave(dir, me.pid)
	assert.deepEqual(fs.readdirSync(dir), [])
})
