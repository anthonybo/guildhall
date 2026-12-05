/**
 * Which panes of a shared tab belong to the session on screen, in the browser's chip row.
 *
 * Reported from a tab of five terminals across three projects: the session's backlog was
 * the last chip, and nothing said whose it was. Same cases as the iPhone's TerminalPaneTests.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import { arrangePanes } from '../web/panes.ts'

const tab = [
	{ surface: 'epg', title: '~/projects/epg', dir: '/TEST-ONLY/epg' },
	{ surface: 'tv', title: '~/projects/tv', dir: '/TEST-ONLY/tv' },
	{ surface: 'chat', title: 'TEST-ONLY spike', dir: '/TEST-ONLY/appletv' },
	{ surface: 'shell', title: 'shell', dir: '/TEST-ONLY/epg' },
	{ surface: 'bl', title: 'Backlog', dir: '/TEST-ONLY/appletv' },
]

test("the session's own backlog joins the chat, the rest stays in tab order", () => {
	const a = arrangePanes(tab, 'chat')
	assert.deepEqual(a.mine.map((p) => p.surface), ['bl'])
	assert.deepEqual(a.others.map((p) => p.surface), ['epg', 'tv', 'shell'])
})

test("another project's backlog is named for its project", () => {
	const a = arrangePanes(tab, 'epg')
	assert.deepEqual(a.mine.map((p) => p.surface), ['shell'])
	assert.equal(a.name(tab[4]), 'Backlog · appletv')
	assert.equal(a.name(tab[1]), '~/projects/tv')
})

test('a server that sends no folders keeps the old row', () => {
	const bare = tab.map(({ surface, title }) => ({ surface, title }))
	const a = arrangePanes(bare, 'chat')
	assert.deepEqual(a.mine, [])
	assert.deepEqual(a.others.map((p) => p.surface), ['epg', 'tv', 'shell', 'bl'])
	assert.equal(a.name(bare[4]), 'Backlog')
})
