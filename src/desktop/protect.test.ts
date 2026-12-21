import assert from 'node:assert/strict'
import { test } from 'node:test'
import { protectedReason } from './protect.ts'

test('processes: a stuck game may be ended', () => {
	assert.equal(protectedReason({ pid: 4242, name: 'PathOfExile_x64' }, [100]), undefined)
	assert.equal(protectedReason({ pid: 4243, name: 'notepad.exe' }, [100]), undefined) // allow-personal: an invented pid for the test
})

test('processes: guildhall, its helper and its parent are never ended from its own page', () => {
	assert.match(protectedReason({ pid: 100, name: 'node' }, [100, 90, 7])!, /guildhall itself/)
	assert.match(protectedReason({ pid: 7, name: 'guildhall-desktop-2f97' }, [100, 90])!, /part of guildhall/)
	assert.match(protectedReason({ pid: 8, name: 'guildhall-tray' }, [100])!, /part of guildhall/)
})

test('processes: the pieces of a Windows session that log you out are refused, by any case', () => {
	for (const name of ['csrss', 'Winlogon.exe', 'DWM', 'lsass', 'sihost']) assert.ok(protectedReason({ pid: 900, name }, []), name)
	assert.ok(protectedReason({ pid: 4, name: 'System' }, []), 'pid 4')
	assert.ok(protectedReason({ pid: Number.NaN, name: 'x' }, []), 'not a pid')
})
