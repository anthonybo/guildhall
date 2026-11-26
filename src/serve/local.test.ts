/**
 * The menu bar's socket: answered by one guildhall at a time, private to this user, and
 * taken over when the one answering goes away. See serve/local.ts.
 *
 * Runs in a temp config directory, so nothing here touches a real room.sock.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import net from 'node:net'
import os from 'node:os'
import path from 'node:path'

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-local-'))
process.env.GUILDHALL_CONFIG_DIR = dir
const { answerLocally, socketPath, stopAnswering } = await import('./local.ts')

/** What a client reads: everything until the server closes. */
const ask = (file: string) =>
	new Promise<string>((done, fail) => {
		let got = ''
		net.connect(file)
			.on('data', (d) => (got += d))
			.on('end', () => done(got))
			.on('error', fail)
	})

const until = async (ok: () => boolean | Promise<boolean>, ms = 2000) => {
	for (const t0 = Date.now(); Date.now() - t0 < ms; await new Promise((r) => setTimeout(r, 20))) if (await ok()) return
	throw new Error('timed out')
}

test('the socket lives beside config.json and only this user can open it', async () => {
	const file = socketPath()
	assert.equal(file, path.join(dir, 'room.sock'))
	answerLocally(() => '{"sessions":[]}')
	// Waited for, not read once: the file appears at bind and is narrowed a moment later.
	await until(() => fs.existsSync(file) && (fs.statSync(file).mode & 0o777) === 0o600)
	assert.equal(await ask(file), '{"sessions":[]}')
	await stopAnswering()
	assert.equal(fs.existsSync(file), false)
})

test('a socket left by a crash is replaced, not deferred to', async () => {
	const file = socketPath()
	// Nothing listening behind it — what a killed process leaves.
	fs.writeFileSync(file, '')
	answerLocally(() => 'TEST-ONLY-mine')
	await until(async () => (await ask(file).catch(() => '')) === 'TEST-ONLY-mine')
	await stopAnswering()
})

test('while another guildhall answers, this one waits, then takes over when it stops', async () => {
	const file = socketPath()
	const other = net.createServer((c) => c.end('TEST-ONLY-other'))
	await new Promise<void>((r) => other.listen(file, r))
	answerLocally(() => 'TEST-ONLY-mine', file, 50)
	await new Promise((r) => setTimeout(r, 200))
	assert.equal(await ask(file), 'TEST-ONLY-other')
	await new Promise<void>((r) => other.close(() => r()))
	await until(async () => (await ask(file).catch(() => '')) === 'TEST-ONLY-mine')
	await stopAnswering()
})

test('a snapshot that throws answers empty rather than crashing', async () => {
	answerLocally(() => {
		throw new Error('TEST-ONLY')
	})
	await until(() => fs.existsSync(socketPath()))
	assert.equal(await ask(socketPath()), '')
	await stopAnswering()
})
