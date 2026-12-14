#!/usr/bin/env node
/**
 * Build the menu bar app, so a Swift compile error cannot pass the commit hook.
 *
 * `npm run check` covered src/ and web/ and knew nothing about swift/. The whole
 * component was unchecked: a compile error, a data race the Swift 6 mode rejects, and a
 * pile of warnings all went in without a gate noticing. The Swift 6 language mode is set
 * in Package.swift, so concurrency mistakes fail here rather than being mentioned in
 * output nobody reads.
 *
 * Skipped, not failed, where there is no toolchain — a Linux or Windows CI box, or a Mac
 * without Xcode, should still be able to check the parts it has. Node rather than sh so
 * that skip works on Windows too.
 */
import { spawnSync } from 'node:child_process'
import './hashes.mjs' // for its chdir to the repo root

if (spawnSync('swift', ['--version'], { stdio: 'ignore' }).error) {
	console.log('swift: no toolchain, skipping the menu bar app')
	process.exit(0)
}

// -warnings-as-errors so the next one is impossible to ignore. The app builds clean
// today, which is the only honest moment to turn this on.
//
// The build's OWN exit status is checked, separately from the text of its output. The
// shell version once branched on GREP's status after a pipe — the `$?`-after-a-pipe
// mistake this project has written down twice — so anything that failed without printing
// the literal "error" (a linker failure, a missing SDK, the compiler crashing) went
// through announcing "builds clean".
// A clean first build prints every compile step; the default 1 MB cap would kill it and
// report "build FAILED (exit null)", which the shell version never did (review).
const r = spawnSync('swift', ['build', '--package-path', 'swift', '-Xswiftc', '-warnings-as-errors'], { encoding: 'utf8', maxBuffer: 64 << 20 })
const out = `${r.stdout ?? ''}${r.stderr ?? ''}`
if (r.status !== 0) {
	console.log(out)
	console.log(`swift: build FAILED (exit ${r.status})`)
	process.exit(1)
}
if (/error|warning:/.test(out)) {
	console.log(out)
	console.log('swift: build produced errors or warnings')
	process.exit(1)
}
console.log('swift: builds clean')
