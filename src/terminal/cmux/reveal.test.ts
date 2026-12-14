/**
 * Showing an off-screen tab for a moment so cmux sizes a pane opened there. It moves the
 * Mac's screen, so what matters most is when it does NOT.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import { AWAY_MS, forgetSized, sizeOffScreen } from './reveal.ts'

const TAB = '0381434D-1330-4105-AEC8-25C08754FB4D'
const SHOWING = '3704304F-A35B-4DCE-B4D7-86AB910C17C1'
const PANE = '7AEB3FD1-1CA8-44D9-ADF6-6B69D65A08F2'

const io = (o: { idle?: number | null; current?: string | null; selectOk?: boolean } = {}) => {
	const selected: string[] = []
	return {
		selected,
		io: {
			idleMs: async () => (o.idle === undefined ? AWAY_MS + 1 : o.idle),
			current: async () => (o.current === undefined ? SHOWING : o.current),
			select: async (w: string) => (selected.push(w), o.selectOk ?? true),
			wait: async () => {},
		},
	}
}

test('a pane in a tab off screen is shown once, then the old tab is put back', async () => {
	forgetSized()
	const a = io()
	assert.equal(await sizeOffScreen(TAB, PANE, a.io), 'shown')
	assert.deepEqual(a.selected, [TAB, SHOWING])
	// Drawn now: the next look leaves the screen alone.
	const b = io()
	assert.equal(await sizeOffScreen(TAB, PANE, b.io), 'skipped')
	assert.deepEqual(b.selected, [])
})

test('never while someone is using the Mac, and it tries again later', async () => {
	forgetSized()
	const busy = io({ idle: 5_000 })
	assert.equal(await sizeOffScreen(TAB, PANE, busy.io), 'in use')
	assert.deepEqual(busy.selected, [])
	const unknown = io({ idle: null })
	assert.equal(await sizeOffScreen(TAB, PANE, unknown.io), 'in use')
	assert.deepEqual(unknown.selected, [])
	const away = io()
	assert.equal(await sizeOffScreen(TAB, PANE, away.io), 'shown')
})

test('a tab already on screen is drawn and is left alone', async () => {
	forgetSized()
	const a = io({ current: TAB })
	assert.equal(await sizeOffScreen(TAB, PANE, a.io), 'on screen')
	assert.deepEqual(a.selected, [])
})

test('nothing moves when the tab on screen cannot be read, or the ids are not ids', async () => {
	forgetSized()
	const a = io({ current: null })
	assert.equal(await sizeOffScreen(TAB, PANE, a.io), 'skipped')
	assert.equal(await sizeOffScreen('workspace:2', PANE, a.io), 'skipped')
	assert.equal(await sizeOffScreen(TAB, '', a.io), 'skipped')
	assert.deepEqual(a.selected, [])
})
