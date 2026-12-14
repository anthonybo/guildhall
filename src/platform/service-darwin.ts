/**
 * The login service on macOS: a launchd LaunchAgent. Moved here unchanged from service.ts
 * when Windows got its own; the reasoning that shaped each step stays beside it.
 */
import { execFileSync, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { logDir } from './paths.ts'
import { sleepSync } from './run.ts'
import type { ServiceBackend, ServiceResult } from './service-types.ts'

const LABEL = 'dev.guildhall.headless'
const agentDir = () => path.join(os.homedir(), 'Library', 'LaunchAgents')
const agentFile = () => path.join(agentDir(), `${LABEL}.plist`)
const domain = () => `gui/${process.getuid?.() ?? 0}`

/** `&`, `<` and `>` are the three that make a plist unparseable rather than wrong. */
const xml = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')

/** Is the job loaded right now? The only honest answer to "is it serving". */
function loaded(): boolean {
	const r = spawnSync('/bin/launchctl', ['print', `${domain()}/${LABEL}`], { stdio: 'ignore' })
	return r.status === 0
}

/**
 * Wait for a bootout to actually take effect.
 *
 * `bootout` returns when the request is accepted, not when the job is gone. A
 * bootstrap into that window fails with `Bootstrap failed: 5: Input/output error`,
 * which is launchd's way of saying the label is already loaded — the failure that
 * broke `--upgrade` on a machine whose app was slower to quit than mine.
 */
function settle(): void {
	for (let i = 0; i < 40 && loaded(); i++) {
		// 250ms, matching the installer's loop. Ten seconds total is far longer than a
		// node process needs and still finite.
		sleepSync(250)
	}
}

/** Write the LaunchAgent, substituting this machine's paths into the template. */
function install(root: string): ServiceResult {
	const template = path.join(root, 'contrib', `${LABEL}.plist`)
	let body: string
	try {
		body = fs.readFileSync(template, 'utf8')
	} catch {
		return { ok: false, why: `cannot read ${template} — is this a git checkout?` }
	}
	// `process.execPath` rather than a PATH lookup: launchd starts the job with almost
	// no environment, so the node that runs it has to be named absolutely. This is the
	// node running right now, which is the one the caller meant.
	body = body
		.replaceAll('/CHANGEME-NODE', xml(process.execPath))
		.replaceAll('/Users/CHANGEME/projects/guildhall', xml(root))
		.replaceAll('/Users/CHANGEME', xml(os.homedir()))
	if (body.includes('CHANGEME')) {
		return { ok: false, why: 'a placeholder survived substitution; refusing to hand launchd a broken job' }
	}
	try {
		fs.mkdirSync(agentDir(), { recursive: true })
		fs.mkdirSync(logDir(), { recursive: true })
		fs.writeFileSync(agentFile(), body)
	} catch (e) {
		return { ok: false, why: `cannot write ${agentFile()}: ${(e as Error).message}` }
	}
	// plutil is the difference between a clear failure here and a job that silently
	// never starts.
	try {
		execFileSync('/usr/bin/plutil', ['-lint', agentFile()], { stdio: 'ignore' })
	} catch {
		return { ok: false, why: `${agentFile()} is not valid plist` }
	}
	return { ok: true, note: 'written' }
}

/** Unload, and wait until launchd agrees it is gone. */
function stop(): boolean {
	spawnSync('/bin/launchctl', ['bootout', `${domain()}/${LABEL}`], { stdio: 'ignore' })
	settle()
	// launchd answers for itself; `loaded()` afterwards is the check, as before.
	return true
}

function start(): ServiceResult {
	// Always bootout first: launchd caches the job definition, so writing the plist
	// changes nothing about a job it is already holding.
	stop()
	const r = spawnSync('/bin/launchctl', ['bootstrap', domain(), agentFile()], { encoding: 'utf8' })
	if (r.status !== 0 && !loaded()) {
		const said = `${r.stdout ?? ''}${r.stderr ?? ''}`.trim()
		return { ok: false, why: said || `launchctl bootstrap exited ${r.status}` }
	}
	return { ok: true, note: 'loaded' }
}

/** The pid launchd currently has for the job, as a string to compare with lsof's. */
function pid(): string | null {
	const r = spawnSync('/bin/launchctl', ['print', `${domain()}/${LABEL}`], { encoding: 'utf8' })
	return /pid = (\d+)/.exec(r.stdout ?? '')?.[1] ?? null
}

/** The job's last exit code, or null when launchd has no opinion yet. */
function lastExit(): number | null {
	const r = spawnSync('/bin/launchctl', ['print', `${domain()}/${LABEL}`], { encoding: 'utf8' })
	const m = /last exit code = (\d+)/.exec(r.stdout ?? '')
	return m ? Number(m[1]) : null
}

export const launchd: ServiceBackend = {
	what: 'launchd',
	file: agentFile,
	logFile: () => path.join(logDir(), 'guildhall-headless.log'),
	loaded,
	install,
	start,
	stop,
	pid,
	lastExit,
	// Not time-bounded: forty polls of lsof and launchctl, as it always was.
	waitMs: Infinity,
}
