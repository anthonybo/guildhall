/**
 * Where caches, logs, the Startup launcher and credentials are looked for, per platform.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { cacheDir, logDir, startupDir } from './paths.ts'
import { claudeToken } from './credentials.ts'
import { holdCommand, windowsHoldScript } from './idle.ts'

const HOME = os.homedir()

test('the Mac keeps what it always had', () => {
	// A literal Mac home, so the expectation holds when this suite runs on Windows CI too.
	assert.equal(cacheDir('/opt/TEST-ONLY-home', 'darwin'), '/opt/TEST-ONLY-home/Library/Caches/guildhall')
	assert.equal(logDir('/opt/TEST-ONLY-home', 'darwin'), '/opt/TEST-ONLY-home/Library/Logs')
})

test('Windows uses LOCALAPPDATA for the real home', () => {
	const env = { LOCALAPPDATA: 'D:\\Profiles\\me\\Local', APPDATA: 'D:\\Profiles\\me\\Roaming' }
	assert.equal(cacheDir(HOME, 'win32', env), 'D:\\Profiles\\me\\Local\\guildhall')
	assert.equal(logDir(HOME, 'win32', env), 'D:\\Profiles\\me\\Local\\guildhall\\logs')
	assert.equal(startupDir(HOME, env), 'D:\\Profiles\\me\\Roaming\\Microsoft\\Windows\\Start Menu\\Programs\\Startup')
})

test('a fixture home never escapes to the real LOCALAPPDATA', () => {
	// ledgercache points `home` at GUILDHALL_HOME in tests; following the environment there
	// would write the real machine's cache from a test.
	const fixture = 'C:\\TEST-ONLY-home'
	assert.equal(cacheDir(fixture, 'win32', { LOCALAPPDATA: 'D:\\real' }), 'C:\\TEST-ONLY-home\\AppData\\Local\\guildhall')
	assert.equal(cacheDir('/tmp/TEST-ONLY-home', 'linux', { XDG_CACHE_HOME: '/real' }), '/tmp/TEST-ONLY-home/.cache/guildhall')
})

test('linux caches under XDG, logs beside the cache', () => {
	assert.equal(cacheDir(HOME, 'linux', {}), path.posix.join(HOME, '.cache', 'guildhall'))
	assert.equal(logDir(HOME, 'linux', { XDG_CACHE_HOME: '/x/cache' }), '/x/cache/guildhall/logs')
})

test('credentials: the Keychain on a Mac, only the file elsewhere', () => {
	const home = fs.mkdtempSync(path.join(os.tmpdir(), 'TEST-ONLY-creds-'))
	fs.mkdirSync(path.join(home, '.claude'))
	fs.writeFileSync(path.join(home, '.claude', '.credentials.json'), JSON.stringify({ claudeAiOauth: { accessToken: 'TEST-ONLY-from-file' } }))
	const asked: string[] = []
	const keychain = (cmd: string) => {
		asked.push(cmd)
		return JSON.stringify({ claudeAiOauth: { accessToken: 'TEST-ONLY-from-keychain' } })
	}
	assert.equal(claudeToken('darwin', keychain, home), 'TEST-ONLY-from-keychain')
	assert.equal(claudeToken('win32', keychain, home), 'TEST-ONLY-from-file')
	assert.deepEqual(asked, ['security'], 'Windows ran the macOS security tool')
	const locked = () => {
		throw new Error('no keychain item')
	}
	assert.equal(claudeToken('darwin', locked, home), 'TEST-ONLY-from-file', 'a Mac without the item lost the file fallback')
	assert.equal(claudeToken('win32', locked, path.join(home, 'nobody')), null)
})

test('awake: caffeinate on a Mac, SetThreadExecutionState on Windows, nothing on Linux', () => {
	assert.deepEqual(holdCommand(true, 42, 'darwin'), { cmd: 'caffeinate', args: ['-dims', '-w', '42'] })
	assert.deepEqual(holdCommand(false, 42, 'darwin'), { cmd: 'caffeinate', args: ['-ims', '-w', '42'] })
	assert.equal(holdCommand(true, 42, 'linux'), null)
	const win = holdCommand(true, 42, 'win32')!
	assert.equal(win.cmd, 'powershell.exe')
	assert.equal(Buffer.from(win.args[win.args.length - 1], 'base64').toString('utf16le'), windowsHoldScript(true, 42))
})

test('the Windows hold watches our pid and writes its flags in decimal', () => {
	const s = windowsHoldScript(false, 42)
	assert.match(s, /Wait-Process -Id 42\b/, 'the assertion would outlive guildhall')
	// 0x80000001: PowerShell 5.1 reads hex 0x80000000 as a negative Int32.
	assert.match(s, /\[uint32\]2147483649\)/)
	assert.match(windowsHoldScript(true, 42), /\[uint32\]2147483651\)/, 'the display flag was dropped')
	assert.doesNotMatch(s, /0x8/)
})
