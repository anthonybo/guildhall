import assert from 'node:assert/strict'
import { test } from 'node:test'
import { type CpuTimes, MIN_GAP_MS, STALE_MS, Usage, WARM_MS, busy, usedFromVmStat } from './usage.ts'

const rest = async () => ({ mem: { used: 4, total: 16 }, disks: [] })

test('usage: load is the share of time not idle between two reads', () => {
	const a = [{ idle: 1000, total: 2000 }, { idle: 500, total: 2000 }]
	const b = [{ idle: 1075, total: 2100 }, { idle: 500, total: 2100 }]
	assert.deepEqual(busy(a, b), { cpu: 62.5, cores: [25, 100] })
})

test('usage: counters that did not move, or a processor that just appeared, read 0', () => {
	const a = [{ idle: 10, total: 20 }]
	assert.deepEqual(busy(a, [{ idle: 10, total: 20 }, { idle: 5, total: 9 }]), { cpu: 0, cores: [0, 0] })
})

test('usage: memory in use on a Mac is active + wired + compressed pages', () => {
	const text = [
		'Mach Virtual Memory Statistics: (page size of 4096 bytes)',
		'Pages free:                               10000.',
		'Pages active:                            200000.',
		'Pages inactive:                          300000.',
		'Pages wired down:                        100000.',
		'Pages occupied by compressor:             50000.',
	].join('\n')
	assert.equal(usedFromVmStat(text), 350000 * 4096)
	assert.equal(usedFromVmStat('nothing like it'), undefined)
})

function rig() {
	let at = 0
	let reads = 0
	const slept: number[] = []
	const usage = new Usage({
		// Each read: 100 more ticks, 40 of them idle, so 60% busy between any two.
		snapshot: (): CpuTimes[] => [{ idle: 40 * ++reads, total: 100 * reads }],
		rest,
		now: () => at,
		sleep: async (ms) => {
			slept.push(ms)
			at += ms
		},
	})
	return { usage, slept, reads: () => reads, wait: (ms: number) => (at += ms) }
}

test('usage: the first ask reads twice, a moment apart, and answers with a real number', async () => {
	const r = rig()
	const v = await r.usage.read()
	assert.equal(v.cpu, 60)
	assert.deepEqual(r.slept, [WARM_MS])
	assert.equal(r.reads(), 2)
})

test('usage: pages asking together, or within a second, share one reading', async () => {
	const r = rig()
	const [a, b] = await Promise.all([r.usage.read(), r.usage.read()])
	assert.equal(a, b)
	r.wait(MIN_GAP_MS - 1)
	assert.equal(await r.usage.read(), a)
	assert.equal(r.reads(), 2)
})

test('usage: a steady asker costs one read each, and a long silence warms up again', async () => {
	const r = rig()
	await r.usage.read()
	r.wait(2_000)
	await r.usage.read()
	assert.equal(r.reads(), 3)
	assert.equal(r.slept.length, 1)
	r.wait(STALE_MS + 1)
	await r.usage.read()
	assert.equal(r.slept.length, 2)
})
