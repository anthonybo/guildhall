import assert from 'node:assert/strict'
import test from 'node:test'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

// Before the import: the config module reads this when it resolves its file.
process.env.GUILDHALL_CONFIG_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'guildhall-test-'))
const { load, configPath } = await import('../../config.ts')

test('Qwen Code sessions are off unless the config says true, so an upgrade does not start showing them', () => {
	assert.equal(load().qwen, false)
	fs.writeFileSync(configPath(), JSON.stringify({ qwen: 'yes' }))
	assert.equal(load().qwen, false, 'only a real true turns it on')
	fs.writeFileSync(configPath(), JSON.stringify({ qwen: true }))
	assert.equal(load().qwen, true)
})
