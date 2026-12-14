/**
 * The herdr host against the real herdr, opt-in: `GUILDHALL_HERDR_LIVE=1 npm test`.
 *
 * Skipped by default because it needs a running herdr server and it types. It only ever
 * touches the workspace it creates itself (labeled TEST-ONLY-…), addresses that one by the
 * id herdr returned, and closes it at the end — never a workspace someone else made.
 */
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { cliRunner, findHerdr } from './cli.ts'
import { herdrHost } from './index.ts'

const live = process.env.GUILDHALL_HERDR_LIVE === '1'
const pause = (ms: number) => new Promise((r) => setTimeout(r, ms))

/** Reads until `ok` holds or ten seconds pass: a shell echoes on its own time. */
async function until(read: () => Promise<string>, ok: (s: string) => boolean): Promise<string> {
	let last = ''
	for (let i = 0; i < 50; i++) {
		last = await read()
		if (ok(last)) return last
		await pause(200)
	}
	return last
}

test('a scratch workspace: spawn, read, type without Enter, clear, close', { skip: !live && 'set GUILDHALL_HERDR_LIVE=1 to run against a real herdr' }, async () => {
	const bin = findHerdr()
	assert.ok(bin, 'herdr is not installed')
	const run = cliRunner(bin)
	const host = herdrHost()
	assert.deepEqual(await host.reach(), { ok: true })

	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-herdr-live-'))
	const made = await host.spawn(dir, 'TEST-ONLY-guildhall-live', 'echo TEST-ONLY-spawned')
	const ws = made.pane?.workspace
	try {
		assert.ok(made.ok, JSON.stringify(made))
		const pane = made.pane!
		const text = async () => {
			const r = await host.text(pane, 40)
			return r.ok ? r.text : `ERROR ${r.error}`
		}
		// the command typed into the new shell ran whole, first character included
		assert.match(await until(text, (s) => /^TEST-ONLY-spawned$/m.test(s)), /^TEST-ONLY-spawned$/m)

		// the snapshot finds the new pane, in its workspace, with where its shell is. Claude
		// never ran in it, so it is not one to borrow and its processes are not asked about.
		host.snapshot()
		await pause(500)
		const shell = host.snapshot().shells.find((s) => s.at.surface === pane.surface)
		assert.ok(shell, 'the new pane is in the snapshot')
		assert.equal(shell.at.workspace, ws)
		assert.equal(shell.hadClaude, false)
		assert.equal(shell.idle, false)
		assert.equal(fs.realpathSync(shell.dir), fs.realpathSync(dir))

		// typed without Enter: on the prompt line, not run
		assert.ok((await host.input(pane, 'echo TEST-ONLY')).ok)
		const typed = await until(text, (s) => /echo TEST-ONLY\s*$/.test(s.trimEnd()))
		assert.match(typed.trimEnd(), /echo TEST-ONLY$/)
		assert.doesNotMatch(typed, /^TEST-ONLY$/m, 'Enter was pressed')

		// and the grid has it too, as render_grid
		const g = await host.grid(pane)
		assert.ok(g.ok)
		const grid = JSON.parse(g.text).render_grid
		assert.ok(grid.rows > 0 && grid.columns > 0)
		assert.ok(grid.row_spans.some((s: { text: string }) => s.text.includes('TEST-ONLY')))

		// ctrl+u clears it
		assert.ok((await host.key(pane, 'ctrl+u')).ok)
		const cleared = await until(text, (s) => !/echo TEST-ONLY\s*$/.test(s.trimEnd()))
		assert.doesNotMatch(cleared.trimEnd(), /echo TEST-ONLY$/)
	} finally {
		if (ws) await run(['workspace', 'close', ws])
		fs.rmSync(dir, { recursive: true, force: true })
	}
})

test('a command typed after the shell has asked a startup question still runs whole', { skip: !live && 'set GUILDHALL_HERDR_LIVE=1 to run against a real herdr' }, async () => {
	// The trap spawn's ctrl+u is for: oh-my-zsh asks "update? [Y/n]" with `read -k 1`, which
	// took the first character of a command typed after it appeared. Typed AHEAD of the
	// question it never shows (oh-my-zsh skips it when input is waiting), which is why the
	// test above passed with the ctrl+u deleted — measured, 3 of 3. So here every keystroke
	// is held back three seconds, past the moment the question appeared on this Mac
	// (visible at 3s, not at 0.4s). With the ctrl+u deleted this fails: the shell runs
	// `cho …`. On a machine without oh-my-zsh, or with no update due, it passes vacuously.
	const bin = findHerdr()
	assert.ok(bin, 'herdr is not installed')
	const real = cliRunner(bin)
	let held = false
	const host = herdrHost({
		run: async (args) => {
			if (!held && args[0] === 'pane' && ['send-keys', 'send-text', 'run'].includes(args[1])) {
				held = true
				await pause(3000)
			}
			return real(args)
		},
	})
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-herdr-live-'))
	const made = await host.spawn(dir, 'TEST-ONLY-guildhall-live-late', 'echo TEST-ONLY-late')
	try {
		assert.ok(made.ok, JSON.stringify(made))
		const read = async () => {
			const r = await host.text(made.pane!, 40)
			return r.ok ? r.text : ''
		}
		const screen = await until(read, (s) => /^TEST-ONLY-late$/m.test(s) || /command not found/.test(s))
		assert.match(screen, /^TEST-ONLY-late$/m, screen)
	} finally {
		if (made.pane) await real(['workspace', 'close', made.pane.workspace])
		fs.rmSync(dir, { recursive: true, force: true })
	}
})
