/**
 * Naming a session that runs in the home folder. On the PC every session ran there, so
 * every row in the app read the same user name and nothing said which chat was which.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import path from 'node:path'
import { homeName, isHome, shortTitle } from './name.ts'

const HOME = path.join(path.sep, 'home', 'TEST-ONLY-user')

test('the home folder is recognized however the path is spelled; a project inside it is not home', () => {
	assert.equal(isHome(HOME, HOME), true)
	assert.equal(isHome(HOME + path.sep, HOME), true)
	assert.equal(isHome(path.join(HOME, 'projects', 'poe'), HOME), false)
	assert.equal(isHome('', HOME), false)
	// Windows and macOS paths are case-insensitive; Linux paths are not.
	assert.equal(isHome(HOME.toUpperCase(), HOME, 'win32'), true)
	assert.equal(isHome(HOME.toUpperCase(), HOME, 'linux'), false)
})

test('a home-folder session is named for its work, then its chat, never the user name', () => {
	const base = 'TEST-ONLY-user'
	assert.equal(homeName(HOME, { work: 'poe', title: 'Plan the build' }, base, HOME), 'poe')
	assert.equal(homeName(HOME, { title: 'Plan the Poe build' }, base, HOME), 'Plan the Poe build')
	assert.equal(homeName(HOME, {}, base, HOME), base, 'nothing known: the folder name, as before')
	// A session in a real project keeps the project's name, whatever its chat says.
	assert.equal(homeName(path.join(HOME, 'guildhall'), { title: 'Fix the room' }, 'guildhall', HOME), 'guildhall')
})

test('a long title is cut at a word, short enough for a headline', () => {
	assert.equal(shortTitle('Help me plan a Path of Exile league starter build'), 'Help me plan a Path of Exile…')
	assert.equal(shortTitle('  Short  one '), 'Short one')
	assert.equal(shortTitle(''), undefined)
})
