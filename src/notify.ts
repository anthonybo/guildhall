/**
 * Tell a phone when a session finishes a turn or starts needing you, through ntfy.
 *
 * WHY NTFY, AND WHY SELF-HOSTED. The iPhone app is signed with a free Apple ID, which cannot
 * use Apple's push service at all (ios/PLAN.md). ntfy's own iOS app can, so guildhall posts
 * each event to an ntfy server running on this Mac, the phone subscribes to it over the
 * tailnet, and tapping the notification opens `guildhall://session/<id>`. The server's
 * `upstream-base-url` makes ntfy.sh relay a wake-up carrying only a message id; the text
 * itself is fetched from the Mac. That is why `target()` below refuses a public host: the
 * title and body are a project name and what a session just said, and posting them to
 * ntfy.sh — one typo away — would publish them to anyone who guesses the topic.
 *
 * ONE NOTIFIER PER MACHINE. The room in a terminal, the headless service and the guard can
 * all run at once, and each polls the same sessions, so each would see the same transition
 * and the phone would buzz two or three times. Only the process that currently answers the
 * menu bar's socket (serve/local.ts) posts. That election already exists, already survives
 * a crash (a dead socket is replaced) and a handover (the next one takes over within its
 * retry), and is checked by inode so a process that lost a race cannot also believe it won.
 * A separate lock file would be a second election with its own stale-lock problem, and the
 * two could disagree about who is in charge.
 *
 * Every process TRACKS transitions whether or not it posts. A process that takes over then
 * already knows what was true a moment ago, rather than seeing every waiting session as new
 * and announcing all of them at once.
 */
import fs from 'node:fs'
import net from 'node:net'
import path from 'node:path'
import { configPath, type NotifySettings } from './config.ts'
import { cut } from './data/describe.ts'
import type { Session, State } from './data/types.ts'

/**
 * How long a new state must hold before it counts. A turn can end and the next begin a
 * second later (a queued message, a hook), and a permission prompt answered at the desk
 * within a few seconds needed nobody's phone. Long enough to absorb both, short enough
 * that a real event is still news. Ticks are 2s in the room and headless, 5s in the guard.
 */
const SETTLE = 6_000
/** A second "done" for the same session this soon after the last is not news. */
const DONE_QUIET = 30_000
/** ntfy answers a local publish in milliseconds; a hung one must not pile up. */
const TIMEOUT = 4_000
/** Posts allowed in flight at once. Past this, events are dropped, not queued: a server
 *  that is down must not turn into a backlog fired all at once when it comes back. */
const IN_FLIGHT = 3

/** What a state means for notifying: someone else's turn, yours, or nobody's. */
type Phase = 'busy' | 'you' | 'idle'
const phaseOf = (s: State): Phase => (s === 'working' || s === 'shell' ? 'busy' : s === 'needs' || s === 'error' ? 'you' : 'idle')

export type Event = { session: Session; kind: 'needs' | 'done' }

/** The JSON body ntfy accepts at its root URL — see https://docs.ntfy.sh/publish/#publish-as-json.
 *  JSON rather than headers because a project name or a sentence can be non-ASCII, and
 *  header values cannot carry that without RFC 2047 encoding. */
export function message(e: Event, topic: string) {
	const s = e.session
	const title = s.distinct ? `${s.proj} (${s.distinct})` : s.proj
	const click = `guildhall://session/${encodeURIComponent(s.id)}`
	if (e.kind === 'needs') {
		const failed = s.state === 'error'
		return {
			topic,
			title,
			message: cut(failed ? `stopped with an error${s.last ? ': ' + s.last : ''}` : s.doing || s.waitingFor || 'needs you', 240),
			// 4 = high: it is waiting on you, and nothing happens until you answer.
			priority: 4,
			tags: [failed ? 'warning' : 'bell'],
			click,
		}
	}
	return { topic, title, message: cut(s.last || 'finished its turn', 240), priority: 3, tags: ['white_check_mark'], click }
}

/**
 * Whether a hostname is on this machine, this network or the tailnet.
 *
 * Names are judged by shape, not resolved: a lookup per post is a cost, and DNS can say
 * anything. Single-label names count because MagicDNS answers them (`mac-mini`); `.ts.net`
 * because that is MagicDNS's full form; `.local` because it is mDNS and so link-local.
 */
export function privateHost(host: string) {
	const h = host.replace(/^\[|\]$/g, '').toLowerCase()
	if (net.isIPv4(h)) {
		const [a, b] = h.split('.').map(Number)
		return a === 127 || a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 169 && b === 254) || (a === 100 && b >= 64 && b <= 127)
	}
	if (net.isIPv6(h)) return h === '::1' || /^f[cd]/.test(h) || /^fe[89ab]/.test(h)
	return h === 'localhost' || h.endsWith('.localhost') || h.endsWith('.ts.net') || h.endsWith('.local') || (h !== '' && !h.includes('.'))
}

/** ntfy's own rule for a topic name. */
const TOPIC = /^[-_A-Za-z0-9]{1,64}$/

/** Where to post, or why not. */
export function target(n: NotifySettings): { url: string } | { why: string } {
	let u: URL
	try {
		u = new URL(n.url)
	} catch {
		return { why: `notify.url is not a URL: ${n.url}` }
	}
	if (u.protocol !== 'http:' && u.protocol !== 'https:') return { why: `notify.url must be http or https, not ${u.protocol}` }
	// A password in the URL lands in config.json, which is the file people paste when
	// asking for help. The token file is where a credential goes.
	if (u.username || u.password) return { why: 'notify.url carries a username or password; put an access token in ntfy-token instead' }
	if (!privateHost(u.hostname)) {
		if (!n.allowPublicHost) return { why: `notify.url ${u.hostname} is not on this machine, the LAN or the tailnet; session text would leave it. Set notify.allowPublicHost to send it anyway` }
		// Off the private network, plain http would be readable by every hop.
		if (u.protocol !== 'https:') return { why: `notify.url ${u.hostname} is public, so it must be https` }
	}
	if (!TOPIC.test(n.topic)) return { why: `notify.topic must be 1-64 letters, digits, - or _` }
	return { url: u.href.replace(/\/+$/, '') + '/' }
}

/** The access token beside config.json, if there is one; never in the repo, never in
 *  config.json. Refused when others can read it, rather than used and left exposed. */
export function token(file = path.join(path.dirname(configPath()), 'ntfy-token')): { token?: string } | { why: string } {
	let st: fs.Stats
	try {
		st = fs.statSync(file)
	} catch {
		return {}
	}
	if (st.mode & 0o077) return { why: `${file} is readable by other users; chmod 600 it` }
	const t = fs.readFileSync(file, 'utf8').trim()
	return t ? { token: t } : {}
}

/**
 * `worked` is whether the session was seen busy since its state last settled. A turn that
 * ends is announced from that, not from the settled state being `busy`: answering a prompt
 * and having the rest of the turn take three seconds never settles as busy, and it still
 * finished.
 */
type Track = { settled: Phase | null; phase: Phase; since: number; worked: boolean; lastDone: number }

export type Options = {
	/** The current setting, read each tick so a change on disk reaches a running process. */
	settings: () => NotifySettings | null
	/** Whether this process is the one that notifies; see the top of this file. */
	leader: () => boolean
	/** Called once per distinct problem, not per tick. */
	log: (line: string) => void
	tokenFile?: string
}

export class Notifier {
	private seen = new Map<string, Track>()
	private started = false
	private inFlight = 0
	private said = ''

	constructor(private o: Options) {}

	/** Feed one poll's sessions. Never waits on the network. */
	observe(sessions: Session[], now = Date.now()) {
		const events: Event[] = []
		const live = new Set<string>()
		for (const s of sessions) {
			live.add(s.id)
			const phase = phaseOf(s.state)
			const t = this.seen.get(s.id)
			if (!t) {
				// Present at startup: already true, so not news. Appearing later with no
				// history: settled is null, so a session that turns up already waiting on
				// you (one stuck before it can start) is announced once it holds.
				this.seen.set(s.id, { settled: this.started ? null : phase, phase, since: now, worked: phase === 'busy', lastDone: -Infinity })
				continue
			}
			if (phase === 'busy') t.worked = true
			if (phase !== t.phase) {
				t.phase = phase
				t.since = now
			}
			if (phase === t.settled || now - t.since < SETTLE) continue
			const worked = t.worked
			t.settled = phase
			t.worked = phase === 'busy'
			if (phase === 'you') events.push({ session: s, kind: 'needs' })
			else if (phase === 'idle' && worked && now - t.lastDone >= DONE_QUIET) {
				t.lastDone = now
				events.push({ session: s, kind: 'done' })
			}
		}
		for (const id of this.seen.keys()) if (!live.has(id)) this.seen.delete(id)
		this.started = true
		if (events.length) this.send(events)
	}

	private say(line: string) {
		if (line === this.said) return
		this.said = line
		this.o.log(line)
	}

	private send(events: Event[]) {
		const n = this.o.settings()
		// Not configured, or not the elected process: the transition is recorded above and
		// nothing is sent. Checked per event batch, so a takeover starts posting at once.
		if (!n || !this.o.leader()) return
		const where = target(n)
		if ('why' in where) return this.say(`notify: not sending — ${where.why}`)
		const auth = token(this.o.tokenFile)
		if ('why' in auth) return this.say(`notify: not sending — ${auth.why}`)
		for (const e of events) {
			if (this.inFlight >= IN_FLIGHT) {
				this.say(`notify: ${where.url} is slow to answer; dropping events rather than queueing them`)
				return
			}
			this.inFlight++
			fetch(where.url, {
				method: 'POST',
				headers: { 'content-type': 'application/json', ...(auth.token ? { authorization: `Bearer ${auth.token}` } : {}) },
				body: JSON.stringify(message(e, n.topic)),
				signal: AbortSignal.timeout(TIMEOUT),
			})
				.then(async (r) => {
					await r.body?.cancel()
					if (!r.ok) return this.say(`notify: ${where.url} answered ${r.status}; check the topic and ntfy-token`)
					if (this.said) {
						this.said = ''
						this.o.log('notify: delivering again')
					}
				})
				.catch((err: Error) => this.say(`notify: could not reach ${where.url} — ${err.name === 'TimeoutError' ? 'timed out' : err.message}`))
				.finally(() => this.inFlight--)
		}
	}
}
