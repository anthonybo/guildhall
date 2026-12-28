/**
 * Which file a terminal picture is, and what is never handed out as one.
 *
 * The route serves a file off this machine, so the rules are the point: an image this
 * session itself read, found by bare name, and nothing else.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

// Set before the import that reads it, as history.test.ts does.
const HOME = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-shown-'))
process.env.GUILDHALL_HOME = HOME

const { shownImage } = await import('./shown.ts')

const ID = 'cccccccc-1111-2222-3333-dddddddddddd'
const DIR = path.join(HOME, '.claude', 'projects', '-tmp-guildhall-fixture-shown')
const FILES = path.join(HOME, 'TEST-ONLY-files')
fs.mkdirSync(DIR, { recursive: true })
fs.mkdirSync(FILES, { recursive: true })

const read = (file: string) =>
	JSON.stringify({
		type: 'assistant',
		timestamp: '2026-10-17T00:00:00.000Z',
		message: { role: 'assistant', content: [{ type: 'tool_use', name: 'Read', input: { file_path: file } }] },
	})

test('an image this session read is found by its name, and the newest read wins', () => {
	const older = path.join(FILES, 'old')
	const newer = path.join(FILES, 'new')
	fs.mkdirSync(older)
	fs.mkdirSync(newer)
	fs.writeFileSync(path.join(older, 'wolf.png'), 'TEST-ONLY')
	fs.writeFileSync(path.join(newer, 'wolf.png'), 'TEST-ONLY')
	fs.writeFileSync(path.join(DIR, `${ID}.jsonl`), [read(path.join(older, 'wolf.png')), read(path.join(newer, 'wolf.png'))].join('\n') + '\n')
	assert.deepEqual(shownImage(ID, 'wolf.png'), { file: path.join(newer, 'wolf.png'), type: 'image/png' })
})

test('anything but a bare image name this session read is refused', () => {
	const notes = path.join(FILES, 'notes.md')
	const unread = path.join(FILES, 'unread.png')
	fs.writeFileSync(notes, 'TEST-ONLY')
	fs.writeFileSync(unread, 'TEST-ONLY')
	fs.writeFileSync(path.join(DIR, `${ID}.jsonl`), [read(notes), read(path.join(FILES, 'gone.png'))].join('\n') + '\n')
	// A file that exists but was never read here, a read file of another type, a read
	// image that has since been deleted, and anything shaped like a path.
	for (const name of ['unread.png', 'notes.md', 'gone.png', `../${path.basename(FILES)}/unread.png`, unread, '.png', '']) {
		assert.equal(shownImage(ID, name), null, `${JSON.stringify(name)} was handed out`)
	}
	assert.equal(shownImage('no-such-session', 'wolf.png'), null)
})

test('a picture asked for a moment before the session recorded it is found as soon as it is', () => {
	const late = path.join(FILES, 'late.png')
	const record = path.join(DIR, `${ID}.jsonl`)
	fs.writeFileSync(late, 'TEST-ONLY')
	fs.writeFileSync(record, read(path.join(FILES, 'other.png')) + '\n')
	assert.equal(shownImage(ID, 'late.png'), null)
	fs.appendFileSync(record, read(late) + '\n')
	assert.deepEqual(shownImage(ID, 'late.png'), { file: late, type: 'image/png' })
})

test('a picture sent with a message is found by its [Image #N], the K-th tag being the K-th picture', async () => {
	const { pastedImage } = await import('./shown.ts')
	const { imageAt } = await import('./history.ts')
	const pic = (s: string) => ({ type: 'image', source: { type: 'base64', media_type: 'image/png', data: Buffer.from(s).toString('base64') } })
	const user = (text: string, ...images: object[]) =>
		JSON.stringify({ type: 'user', timestamp: '2026-12-14T00:00:00.000Z', message: { role: 'user', content: [{ type: 'text', text }, ...images] } })
	const lines = [user('[Image #3] [Image #4] which is wider?', pic('TEST-ONLY-three'), pic('TEST-ONLY-four')), user('no picture here [Image #9] is only quoted'), user('[Image #5]', pic('TEST-ONLY-five'))]
	fs.writeFileSync(path.join(DIR, `${ID}.jsonl`), lines.join('\n') + '\n')
	const bytes = (n: number) => {
		const ref = pastedImage(ID, n)
		return ref ? imageAt(ID, ref)?.bytes.toString() : null
	}
	assert.equal(bytes(4), 'TEST-ONLY-four')
	assert.equal(bytes(3), 'TEST-ONLY-three')
	assert.equal(bytes(5), 'TEST-ONLY-five')
	// Named in text with no picture beside it, never sent, or not a number at all.
	assert.equal(bytes(9), null)
	assert.equal(bytes(6), null)
	assert.equal(pastedImage(ID, 0), null)
	assert.equal(pastedImage(ID, 1.5), null)
})
