/**
 * Which terminal hosts are on. The default decides where a person's new tabs open, so it
 * must not move under someone who has always used cmux on the Mac.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import { type Host, type HostName, type Seat, type Snapshots, enabled, seatsOf } from './index.ts'
import { emptySnapshot } from './host.ts'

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

test('a session two hosts claim goes to the one where it is attached now, either order', () => {
	// It ran in a cmux tab, exited, and was resumed in herdr: cmux's resumeBinding still
	// names the old tab. Routed there, a message from the phone was typed into a bare zsh.
	const seat = (host: HostName, live?: true): Seat => ({ host, tab: 1, workspace: `TEST-ONLY-${host}`, unread: false, surface: `TEST-ONLY-${host}-pane`, panes: [], ...(live ? { live } : {}) })
	const snaps = (...s: [HostName, Seat][]): Snapshots => s.map(([name, at]) => ({ host: { name } as Host, snap: { ...emptySnapshot(), seats: new Map([['X', at]]) } }))
	assert.equal(seatsOf(snaps(['cmux', seat('cmux')], ['herdr', seat('herdr', true)])).get('X')?.host, 'herdr')
	assert.equal(seatsOf(snaps(['herdr', seat('herdr')], ['cmux', seat('cmux', true)])).get('X')?.host, 'cmux')
	// Among equals, the earlier host as before.
	assert.equal(seatsOf(snaps(['cmux', seat('cmux')], ['herdr', seat('herdr')])).get('X')?.host, 'cmux')
	assert.equal(seatsOf(snaps(['cmux', seat('cmux', true)], ['herdr', seat('herdr', true)])).get('X')?.host, 'cmux')
})

test('a list naming nothing known falls back to the default rather than to no host', () => {
	assert.deepEqual(names('', 'win32'), ['herdr'])
	assert.deepEqual(names('tmux', 'darwin'), ['cmux', 'herdr'])
})
