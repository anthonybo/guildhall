#!/usr/bin/env node
/**
 * Fail if docs/ no longer matches what the code renders.
 *
 * The images are deterministic, so a difference means somebody changed how the app looks
 * and did not regenerate — which is how a README quietly starts lying about the program.
 * Run `npm run docs` to fix.
 *
 * Node rather than sh + shasum, so it runs on Windows. That depends on the SVGs being
 * checked out with LF endings, which .gitattributes pins: with Git's default
 * autocrlf on Windows the checkout would be CRLF, the regenerated file LF, and this
 * would fail on every Windows machine for no real reason.
 */
import { spawnSync } from 'node:child_process'
import { hashes } from './hashes.mjs'

const files = () => hashes('docs', (n) => n.endsWith('.svg'))
const before = files()
const r = spawnSync(process.execPath, ['tools/make-docs-images.mjs'], { stdio: ['ignore', 'ignore', 'inherit'] })
if (r.status !== 0) process.exit(r.status ?? 1)
if (before !== files()) {
	console.error('docs/ images are stale — regenerated them for you. Commit the change.')
	process.exit(1)
}
