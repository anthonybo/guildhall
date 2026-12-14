/**
 * A fingerprint of some files, for the "is this generated output stale" checks — the job
 * `shasum` did when they were shell scripts. Names are part of it, so a file appearing or
 * vanishing is a difference too. Paths are relative to the repo root.
 */
import crypto from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

export const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
process.chdir(root)

/** `dir` filtered by `keep`, or an explicit list of files when `dir` is an array. */
export function hashes(dir, keep = () => true) {
	let names
	if (Array.isArray(dir)) names = dir
	else {
		try {
			names = fs
				.readdirSync(dir)
				.filter(keep)
				.sort()
				.map((n) => path.join(dir, n))
		} catch {
			return 'none'
		}
	}
	return names
		.map((f) => {
			try {
				return `${crypto.createHash('sha1').update(fs.readFileSync(f)).digest('hex')}  ${f}`
			} catch {
				return `missing  ${f}`
			}
		})
		.join('\n')
}
