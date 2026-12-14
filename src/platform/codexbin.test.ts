/**
 * How the codex CLI is started, per platform. Pure: `exists` is handed in, so the Windows
 * answers are checked on a Mac and the Mac answers on Windows CI.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import { codexCommand } from './codexbin.ts'

const only = (...present: string[]) => (p: string) => present.includes(p)
const NODE = 'C:\\TEST-ONLY\\node.exe'

test('the Mac keeps what it always had', () => {
	const env = { HOME: '/opt/TEST-ONLY-home' }
	assert.deepEqual(codexCommand('darwin', env, only('/opt/TEST-ONLY-home/.local/bin/codex')), { file: '/opt/TEST-ONLY-home/.local/bin/codex', pre: [] })
	assert.deepEqual(codexCommand('darwin', env, only('/opt/homebrew/bin/codex')), { file: '/opt/homebrew/bin/codex', pre: [] })
	assert.deepEqual(codexCommand('darwin', env, only()), { file: 'codex', pre: [] })
	assert.deepEqual(codexCommand('darwin', { ...env, GUILDHALL_CODEX: '/x/codex' }, only()), { file: '/x/codex', pre: [] })
})

test('an npm install on Windows runs codex.js under node, never the .cmd shim', () => {
	// The bug: execFile('codex') on Windows answered "spawn codex ENOENT" with codex
	// installed, because npm installs codex.cmd and libuv only looks for .exe/.com. A .cmd
	// needs a shell, and the message is an argument a shell would interpret.
	const env = { APPDATA: 'C:\\Users\\TEST-ONLY\\AppData\\Roaming', PATH: 'C:\\Windows\\system32' }
	const js = 'C:\\Users\\TEST-ONLY\\AppData\\Roaming\\npm\\node_modules\\@openai\\codex\\bin\\codex.js'
	const cmd = 'C:\\Users\\TEST-ONLY\\AppData\\Roaming\\npm\\codex.cmd'
	const got = codexCommand('win32', env, only(js, cmd), NODE)
	assert.deepEqual(got, { file: NODE, pre: [js] })
	assert.doesNotMatch(got.file, /\.cmd$/i, 'a .cmd cannot be started without a shell')
})

test('a prefix found on PATH (nvm-windows, a custom prefix) is used too', () => {
	const env = { PATH: 'C:\\Windows\\system32;C:\\nvm4w\\nodejs' }
	const js = 'C:\\nvm4w\\nodejs\\node_modules\\@openai\\codex\\bin\\codex.js'
	assert.deepEqual(codexCommand('win32', env, only(js), NODE), { file: NODE, pre: [js] })
})

test('a native codex.exe on PATH is started directly', () => {
	const env = { PATH: 'C:\\TEST-ONLY\\bin' }
	assert.deepEqual(codexCommand('win32', env, only('C:\\TEST-ONLY\\bin\\codex.exe'), NODE), { file: 'C:\\TEST-ONLY\\bin\\codex.exe', pre: [] })
})

test('GUILDHALL_CODEX on Windows may name the script or the binary', () => {
	assert.deepEqual(codexCommand('win32', { GUILDHALL_CODEX: 'D:\\c\\codex.js' }, only(), NODE), { file: NODE, pre: ['D:\\c\\codex.js'] })
	assert.deepEqual(codexCommand('win32', { GUILDHALL_CODEX: 'D:\\c\\codex.exe' }, only(), NODE), { file: 'D:\\c\\codex.exe', pre: [] })
})

test('nothing installed falls back to the bare name, so the failure is reported, not hidden', () => {
	assert.deepEqual(codexCommand('win32', { PATH: 'C:\\Windows' }, only(), NODE), { file: 'codex', pre: [] })
})
