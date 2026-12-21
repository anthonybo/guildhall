#!/usr/bin/env node
/**
 * Fail if web/app.js or web/app.css no longer matches what the sources compile to.
 *
 * The bundle is a tracked build artifact, so it can disagree with the source it was built
 * from — and when it does, the browser draws a different program than the terminal. That
 * is exactly what happened to the nameplates: the terminal tripled them while the browser
 * kept serving the old 1:1 plates.
 *
 * Only `npm start` and `npm run build` rebuild it, so anyone who edits the room and
 * releases without having run the app ships the stale one. esbuild's output is byte-stable
 * for the same input, so a difference here is always a real drift. Run `npm run build`.
 *
 * Node rather than sh + shasum so it runs on Windows (see check-docs-images.mjs for the
 * line-ending half of that). npm is run through `npm_execpath` — the npm that is running
 * this script — because on Windows `npm` itself is a `.cmd` that needs a shell to start.
 */
import { spawnSync } from 'node:child_process'
import { hashes } from './hashes.mjs'

// desk.js: the desktop view, a second bundle loaded on demand (web/deskbutton.ts).
const files = () => hashes(['web/app.js', 'web/desk.js', 'web/app.css'])
const before = files()
const npm = process.env.npm_execpath
const r = npm
	? spawnSync(process.execPath, [npm, 'run', '--silent', 'build:web'], { stdio: 'inherit' })
	: spawnSync('npm', ['run', '--silent', 'build:web'], { stdio: 'inherit', shell: process.platform === 'win32' })
if (r.status !== 0) process.exit(r.status ?? 1)
if (before !== files()) {
	console.error('web/app.js or web/app.css was stale — rebuilt it for you. Commit the change.')
	process.exit(1)
}
