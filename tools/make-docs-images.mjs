#!/usr/bin/env node
/**
 * Regenerate the README images. From the repo root:
 *
 *     node tools/make-docs-images.mjs
 *
 * Everything is drawn from the fictional office in src/demo.ts, so the images are
 * reproducible, contain nobody's real project names or half-finished sentences, and
 * change only when the layout does.
 *
 * tools/shot.ts composites the same layers the terminal does — sprites, monitors and
 * level badges are kitty images, so a plain ANSI capture would show only the half-block
 * fallback, which looks like a different program.
 *
 * Node rather than sh so `npm run check` runs on Windows, where npm scripts go through
 * cmd.exe. tsx is run through this node by its own entry file, not `npx`: on Windows npx
 * is a `.cmd` shim that cannot be started without a shell.
 *
 * docs/room.gif is deliberately NOT built here — run `npm run docs:gif` for it. This
 * script is what `npm run check:docs` executes on every commit, and the GIF does not
 * belong on that path: it needs ffmpeg, which is a fair thing to ask of whoever
 * regenerates an animation and not of everyone who commits, and two ffmpeg passes over 72
 * frames is slow enough to notice in a pre-commit hook. It is also not byte-reproducible
 * across ffmpeg versions, so the hash check that guards the SVGs would fail on a different
 * machine for no real reason. The animation only changes when the room layout does.
 */
import { spawnSync } from 'node:child_process'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const tsx = path.join(root, 'node_modules', 'tsx', 'dist', 'cli.mjs')

for (const [cols, rows, out] of [
	['100', '58', 'docs/room.svg'],
	['72', '40', 'docs/narrow.svg'],
]) {
	const r = spawnSync(process.execPath, [tsx, 'tools/shot.ts', '--cols', cols, '--rows', rows, '-o', out], { cwd: root, stdio: 'inherit' })
	if (r.status !== 0) process.exit(r.status ?? 1)
}
