import assert from 'node:assert/strict'
import test, { beforeEach } from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-guildhall-looks-'))
process.env.GUILDHALL_CONFIG_DIR = dir
const { lookAt, rerollLook, resetLooks, stableLooks } = await import('./looks.ts')

beforeEach(() => {
	fs.rmSync(path.join(dir, 'looks.json'), { force: true })
	resetLooks()
})

const slots = (m: Map<string, { palette: number; hueShift: number }>) =>
	Object.fromEntries([...m].map(([id, l]) => [id, `${l.palette}/${l.hueShift}`]))

test('a session keeps its look when another starts or ends ahead of it', () => {
	const before = slots(stableLooks(['b', 'c', 'd']))
	// 'a' sorts first: by index it would have pushed b, c and d each onto the next look.
	const joined = slots(stableLooks(['a', 'b', 'c', 'd']))
	assert.equal(joined.b, before.b)
	assert.equal(joined.c, before.c)
	assert.equal(joined.d, before.d)
	const left = slots(stableLooks(['c', 'd']))
	assert.equal(left.c, before.c)
	assert.equal(left.d, before.d)
})

test('the first sessions look as they always did, and live looks never collide', () => {
	const first = stableLooks(['a', 'b', 'c'])
	assert.deepEqual([...first.values()], [lookAt(0), lookAt(1), lookAt(2)])
	stableLooks(['b', 'c'])
	// 'a' left; the next newcomer takes its free slot rather than a seventh look.
	const next = slots(stableLooks(['b', 'c', 'e']))
	assert.equal(next.e, `${lookAt(0).palette}/${lookAt(0).hueShift}`)
	assert.equal(new Set(Object.values(next)).size, 3)
})

test('a session gone for a moment comes back as itself', () => {
	const was = slots(stableLooks(['a', 'b']))
	stableLooks(['b'])
	assert.equal(slots(stableLooks(['a', 'b'])).a, was.a)
})

test('the looks survive a restart', () => {
	const was = slots(stableLooks(['x', 'y', 'z']))
	resetLooks() // a new process: nothing in memory, the file is all there is
	assert.deepEqual(slots(stableLooks(['a', 'x', 'y', 'z'])).x, was.x)
	assert.equal(slots(stableLooks(['a', 'x', 'y', 'z'])).z, was.z)
})

test('a reroll gives a look nobody live wears, and it sticks', () => {
	const before = slots(stableLooks(['a', 'b', 'c']))
	const fresh = rerollLook('a', ['a', 'b', 'c'], () => 0.5)
	assert.ok(fresh)
	const after = slots(stableLooks(['a', 'b', 'c']))
	assert.notEqual(after.a, before.a, 'a reroll that changes nothing')
	assert.notEqual(after.a, after.b)
	assert.notEqual(after.a, after.c)
	assert.equal(after.b, before.b, 'a reroll moved someone else')
	assert.equal(rerollLook('gone', ['a', 'b', 'c']), null)
})

test('another process dealing or rerolling is seen on the next poll', async () => {
	stableLooks(['a', 'b'])
	// Another process (the terminal room, say) rerolls 'b' and writes the file.
	const file = path.join(dir, 'looks.json')
	const theirs = JSON.parse(fs.readFileSync(file, 'utf8'))
	theirs.b = 20
	await new Promise((r) => setTimeout(r, 20)) // a later mtime than this process's write
	fs.writeFileSync(file, JSON.stringify(theirs))
	assert.equal(slots(stableLooks(['a', 'b'])).b, `${lookAt(20).palette}/${lookAt(20).hueShift}`)
})

test('a damaged file costs only the remembering', () => {
	fs.writeFileSync(path.join(dir, 'looks.json'), '{not json')
	assert.equal(stableLooks(['a']).size, 1)
	fs.writeFileSync(path.join(dir, 'looks.json'), JSON.stringify({ a: 0, b: 0, c: -1, d: 'x' }))
	resetLooks()
	const m = slots(stableLooks(['a', 'b']))
	assert.notEqual(m.a, m.b, 'two live sessions on one slot are told apart')
})
