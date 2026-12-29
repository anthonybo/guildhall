#!/usr/bin/env node
/**
 * A stand-in for the Windows desktop helper (windows/desktop/*.cs), speaking the same
 * protocol over stdin/stdout, so the desktop view and the process list can be driven on
 * a Mac. Started by the server when GUILDHALL_DESKTOP_HELPER points here (src/desktop/helper.ts).
 *
 *   FAKE_DESKTOP_JPEG  a JPEG that stands for the screen (required for pictures); cut and
 *                      scaled to what each grab asks with macOS's `sips`, so a picture is
 *                      as sharp or as blurry as the real helper's would be
 *   FAKE_DESKTOP_LOG   a file to append every grab line to
 *
 * Every process is invented; `kill` removes it from the list and ends nothing.
 */
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import readline from 'node:readline'

const source = process.env.FAKE_DESKTOP_JPEG
const size = source && execFileSync('sips', ['-g', 'pixelWidth', '-g', 'pixelHeight', source]).toString().match(/\d+(?=\s*$)/gm).map(Number)

/** The picture a grab line asks for: `grab <screen> <width> <q> [h <x> <y> <w> <h>]`. */
function grab(line) {
	const [, , width, q, , ...part] = line.split(' ')
	const [x, y, w, h] = part.length === 4 ? part.map(Number) : [0, 0, 10_000, 10_000]
	const [W, H] = size
	const cut = [Math.round((W * w) / 10_000), Math.round((H * h) / 10_000)]
	const out = path.join(os.tmpdir(), `fake-desktop-${process.pid}.jpg`)
	const sips = (...args) => execFileSync('sips', [...args, '--out', out].map(String), { stdio: 'ignore' })
	// Two runs: in one, sips scales before it cuts, and the cut lands outside: all black.
	if (part.length === 4) sips('--cropOffset', Math.round((H * y) / 10_000), Math.round((W * x) / 10_000), '-c', cut[1], cut[0], source)
	sips('--resampleWidth', Math.min(Number(width), cut[0]), '-s', 'format', 'jpeg', '-s', 'formatOptions', q, part.length === 4 ? out : source)
	const jpeg = fs.readFileSync(out)
	fs.unlinkSync(out)
	return jpeg
}
const procs = [
	{ pid: 4100, name: 'PathOfExileSteam', title: 'Path of Exile 2', mb: 6144, cpu: 38.5 },
	{ pid: 4200, name: 'chrome', title: 'guildhall — Google Chrome', mb: 812, cpu: 6.2 },
	{ pid: 4300, name: 'WindowsTerminal', title: 'herdr', mb: 210, cpu: 1.4 },
	{ pid: 4400, name: 'node', title: null, mb: 160, cpu: 0.8 },
	{ pid: 4500, name: 'notepad', title: 'notes.txt - Notepad', mb: 24, cpu: 0 },
	{ pid: 4600, name: 'dwm', title: null, mb: 120, cpu: 2.1 },
]

let last = ''
const reply = (type, body) => {
	const head = Buffer.alloc(5)
	head[0] = type.charCodeAt(0)
	head.writeInt32LE(body.length, 1)
	process.stdout.write(Buffer.concat([head, body]))
}
const json = (v) => reply('J', Buffer.from(JSON.stringify(v)))
const error = (s) => reply('E', Buffer.from(s))

readline.createInterface({ input: process.stdin }).on('line', (line) => {
	const [cmd, a] = line.trim().split(' ')
	if (cmd === 'screens') return json([{ i: 0, x: 0, y: 0, w: 1920, h: 1080, primary: false }, { i: 1, x: 1920, y: 0, w: 2560, h: 1440, primary: true }])
	if (cmd === 'grab') {
		if (process.env.FAKE_DESKTOP_LOG) fs.appendFileSync(process.env.FAKE_DESKTOP_LOG, `${line}\n`)
		if (!source) return error('FAKE_DESKTOP_JPEG is not set')
		// The picture never changes, so, like the real helper, the same grab again is "same":
		// the film (src/desktop/film.ts) asks two dozen times a second, and `sips` cannot.
		if (line === last) return reply('S', Buffer.alloc(0))
		last = line
		return reply('I', grab(line.trim()))
	}
	if (cmd === 'procs') return json(procs)
	if (cmd === 'stats') return json({ cpuMs: 0, grabs: 0, wallMs: {} })
	if (cmd === 'kill') {
		const pid = Number(a)
		const name = line.trim().split(' ').slice(2).join(' ')
		const i = procs.findIndex((p) => p.pid === pid)
		if (i < 0) return error('it has already exited')
		if (procs[i].name !== name) return error('that pid is now a different program; refresh the list')
		procs.splice(i, 1)
		return json({ ok: true })
	}
	error('unknown command')
})
