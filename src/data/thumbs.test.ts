/**
 * Telling Claude Code's nameless thumbnails apart. A wrong picture is worse than none, so
 * half of these are about when NOT to answer.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import type { Entry } from './history.ts'
import { landmarks, matchThumbs } from './thumbs.ts'
import { pictures } from '../../web/picture.ts'

const P = '\u{10EEEE}\u0305'
type Row = string | string[]
/** A row is text, or the ids of the pictures beside each other on it: framed, as Claude
 *  Code draws its own, unless the id is marked `!` as the plugin's. */
function grid(rows: Row[]) {
	const ids = [...new Set(rows.flatMap((r) => (typeof r === 'string' ? [] : r.map((id) => id.replace('!', '')))))]
	const styles = [{ id: 0, foreground: '#E6E6E6' }, ...ids.map((id, i) => ({ id: i + 1, foreground: `#${id}` }))]
	const row_spans = rows.flatMap((r, row) =>
		typeof r === 'string' ? [{ row, column: 0, text: r, style_id: 0 }] : r.flatMap((id, i) => [
					...(id.startsWith('!') ? [] : [{ row, column: 1 + i * 10, text: '│ ', style_id: 0 }]),
					{ row, column: 3 + i * 10, text: P.repeat(7), style_id: ids.indexOf(id.replace('!', '')) + 1 },
				]),
	)
	return { rows: rows.length, styles, row_spans }
}
const says = (text: string, role: Entry['role'] = 'assistant'): Entry => ({ at: '', role, kind: 'text', text })
const call = (id: string, tool = 'browser', text = ''): Entry => ({ at: '', role: 'assistant', kind: 'tool', tool, text, id })
const image = (of: string, ref: string): Entry => ({ at: '', role: 'user', kind: 'image', text: '', image: ref, for: of })
const match = (rows: Row[], entries: Entry[]) => Object.fromEntries(matchThumbs(landmarks(grid(rows)), entries))
const FRAME = '  ╭────────╮ ╭────────╮'

const FIRST = 'It is the **right account**: next, the `largest` items in each.'
const SECOND = 'Two things account for most of it, so I will check the dates.'
const talk = [says(FIRST), call('a'), image('a', '10:0'), image('a', '10:1'), says(SECOND), call('b'), image('b', '20:0')]

test('thumbnails between two messages are the images between them', () => {
	const rows = ['⏺ It is the right account: next, the', '  largest items in each.', FRAME, ['AA0001', 'AA0002'], ['AA0001', 'AA0002'], '⏺ Two things account for most of it, so', FRAME, ['AA0003']]
	assert.deepEqual(match(rows, talk), { AA0001: '10:0', AA0002: '10:1', AA0003: '20:0' })
})

test('with one end off the screen they are counted from the other', () => {
	assert.deepEqual(match([['AA0002'], '⏺ Two things account for most of it, so'], talk), { AA0002: '10:1' })
	assert.deepEqual(match(['⏺ It is the right account: next, the', ['AA0001']], talk.slice(0, 4)), { AA0001: '10:0' })
})

test('nothing is answered when it could be another picture', () => {
	const between = ['⏺ It is the right account: next, the', ['AA0001'], '⏺ Two things account for most of it, so']
	assert.deepEqual(match(between, talk), {}, 'one thumbnail for two images')
	assert.deepEqual(match([['AA0001']], talk), {}, 'no message to go by')
	assert.deepEqual(match(['⏺ yes', ['AA0001']], [says('yes'), ...talk]), {}, 'a message too short to be one of a kind')
	const unplaced = ['⏺ It is the right account: next, the', '⏺ Some line the record words otherwise', ['AA0001']]
	assert.deepEqual(match(unplaced, talk.slice(0, 4)), {}, 'either side of a message that could not be placed')
})

test('calls made together count in the order they were made, not answered', () => {
	const e = [says(SECOND), call('a'), call('b'), image('b', '2:0'), image('a', '3:0')]
	assert.deepEqual(match(['⏺ Two things account for most of it, so', ['AA0001', 'AA0002']], e), { AA0001: '3:0', AA0002: '2:0' })
})

test('a preview that names its file has to agree', () => {
	const e = [says(SECOND), call('a', 'Read', '/tmp/TEST-ONLY/one.png'), image('a', '1:0')]
	const rows = (name: string) => ['⏺ Two things account for most of it, so', name, ['!AA0001']]
	assert.deepEqual(match(rows('one.png'), e), { AA0001: '1:0' })
	assert.deepEqual(match(rows('two.png'), e), {})
})

test("the plugin's preview of the same file is not counted as another image", () => {
	const e = [says(SECOND), call('a', 'Read', '/tmp/TEST-ONLY/one.png'), image('a', '1:0'), call('b'), image('b', '2:0')]
	const rows = ['⏺ Two things account for most of it, so', ['AA0001', 'AA0002'], 'one.png', ['!AA0003']]
	assert.deepEqual(match(rows, e), { AA0001: '1:0', AA0002: '2:0', AA0003: '1:0' })
})

test('the browser draws each thumbnail, and names none after a file the text mentions', () => {
	const g = grid(['⏺ Compared with other.png', FRAME, ['AA0001', 'AA0002'], ['AA0001', 'AA0002'], 'shot.png', ['!AA0003']])
	assert.deepEqual(
		pictures(g.row_spans, g.rows).map((p) => [p.top, p.bottom, p.left, p.name]),
		[[2, 3, 3, null], [2, 3, 13, null], [5, 5, 3, 'shot.png']],
	)
})
