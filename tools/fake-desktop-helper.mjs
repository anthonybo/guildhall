#!/usr/bin/env node
/**
 * A stand-in for the Windows desktop helper (windows/desktop/*.cs), speaking the same
 * protocol over stdin/stdout, so the desktop view and the process list can be driven on
 * a Mac. Started by the server when GUILDHALL_DESKTOP_HELPER points here (src/desktop/helper.ts).
 *
 *   FAKE_DESKTOP_JPEG  a JPEG to answer every grab with (required for pictures)
 *
 * Every process is invented; `kill` removes it from the list and ends nothing.
 */
import fs from 'node:fs'
import readline from 'node:readline'

const jpeg = process.env.FAKE_DESKTOP_JPEG ? fs.readFileSync(process.env.FAKE_DESKTOP_JPEG) : undefined
const procs = [
	{ pid: 4100, name: 'PathOfExileSteam', title: 'Path of Exile 2', mb: 6144, cpu: 38.5 },
	{ pid: 4200, name: 'chrome', title: 'guildhall — Google Chrome', mb: 812, cpu: 6.2 },
	{ pid: 4300, name: 'WindowsTerminal', title: 'herdr', mb: 210, cpu: 1.4 },
	{ pid: 4400, name: 'node', title: null, mb: 160, cpu: 0.8 },
	{ pid: 4500, name: 'notepad', title: 'notes.txt - Notepad', mb: 24, cpu: 0 },
	{ pid: 4600, name: 'dwm', title: null, mb: 120, cpu: 2.1 },
]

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
	if (cmd === 'grab') return jpeg ? reply('I', jpeg) : error('FAKE_DESKTOP_JPEG is not set')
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
