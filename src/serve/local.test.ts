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

/**
 * A stand-in for another guildhall. Errors are swallowed as the real one does: the claim
 * probe connects and hangs up at once, and writing to it is an EPIPE — unhandled, that
 * failed this file in 1 to 5 runs of 10.
 */
const otherGuildhall = () =>
	net.createServer((c) => {
		c.on('error', () => {})
		c.end('TEST-ONLY-other')
	})

const until = async (ok: () => boolean | Promise<boolean>, ms = 2000) => {
	for (const t0 = Date.now(); Date.now() - t0 < ms; await new Promise((r) => setTimeout(r, 20))) if (await ok()) return
	throw new Error('timed out')
}

test('the socket lives beside config.json and only this user can open it', async () => {
	const file = socketPath()
	assert.equal(file, path.join(dir, 'room.sock'))
	answerLocally(() => '{"sessions":[]}')
	// Read the moment it appears: it is narrowed before it is renamed into place, so there
	// is no instant at which it is open wider.
	await until(() => fs.existsSync(file))
	assert.equal(fs.statSync(file).mode & 0o777, 0o600)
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
	const other = otherGuildhall()
	await new Promise<void>((r) => other.listen(file, r))
	answerLocally(() => 'TEST-ONLY-mine', file, 50)
	await new Promise((r) => setTimeout(r, 200))
	assert.equal(await ask(file), 'TEST-ONLY-other')
	await new Promise<void>((r) => other.close(() => r()))
	await until(async () => (await ask(file).catch(() => '')) === 'TEST-ONLY-mine')
	await stopAnswering()
})

test('a guildhall whose socket was replaced lets go without deleting the replacement', async () => {
	const file = socketPath()
	answerLocally(() => 'TEST-ONLY-mine', file, 50)
	await until(async () => (await ask(file).catch(() => '')) === 'TEST-ONLY-mine')
	// What a second guildhall that raced for a dead socket does: bind elsewhere, rename over.
	const other = otherGuildhall()
	await new Promise<void>((r) => other.listen(`${file}.TEST-ONLY`, r))
	fs.renameSync(`${file}.TEST-ONLY`, file)
	await new Promise((r) => setTimeout(r, 300))
	assert.equal(await ask(file), 'TEST-ONLY-other')
	await stopAnswering()
	assert.equal(await ask(file), 'TEST-ONLY-other', 'stopping must not remove a socket that is not ours')
	await new Promise<void>((r) => other.close(() => r()))
	// `other` was bound elsewhere and renamed, so closing it left its file at `file`.
	fs.rmSync(file, { force: true })
})

test('a config directory that fits room.sock also fits the private name it is bound at first', async () => {
	// Measured: binding at `room.sock.<pid>` failed for every path 99-103 bytes long, so
	// nothing ever answered there. 104 is the limit for the whole path, terminator included.
	const base = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-'))
	const long = path.join(base, 'x'.repeat(103 - base.length - '/room.sock'.length - 1))
	fs.mkdirSync(long)
	const file = path.join(long, 'room.sock')
	assert.equal(file.length, 103)
	answerLocally(() => 'TEST-ONLY-long', file)
	await until(async () => (await ask(file).catch(() => '')) === 'TEST-ONLY-long')
	await stopAnswering(file)
	fs.rmSync(base, { recursive: true })
})

test('a snapshot that throws answers empty rather than crashing', async () => {
	answerLocally(() => {
		throw new Error('TEST-ONLY')
	})
	await until(() => fs.existsSync(socketPath()))
	assert.equal(await ask(socketPath()), '')
	await stopAnswering()
})
