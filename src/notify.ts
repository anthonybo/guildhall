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
/**
 * The same for "needs you", unless the session did some work in between. A session whose
 * state flaps between waiting and idle every few seconds would otherwise buzz each time it
 * settles; a session that asks, is answered, works, and asks again is a new question and
 * goes out at once — answering from the phone and then waiting 30s for the next prompt to
 * arrive would make the phone the slow way to work.
 */
const NEEDS_QUIET = 30_000
/**
 * How long a session missing from the poll keeps its history. One poll can miss a session
 * that is still there (a transcript mid-rewrite, a process table read at the wrong moment),
 * and forgetting it at once made its return look like a new session that turned up already
 * waiting, announced again 6s later. A minute covers a hiccup and is short enough that a
 * session that really ended is not tracked for long.
 */
const GONE_GRACE = 60_000
/** ntfy answers a local publish in milliseconds; a hung one must not pile up. */
const TIMEOUT = 4_000
/**
 * Posts allowed in flight at once. Judged against the posts still pending from EARLIER
 * polls, because that is what "the server is slow" means: four sessions settling in the
 * same poll is ordinary with an agent team and says nothing about the server. Past the
 * cap, events are dropped, not queued — a server that is down must not turn into a backlog
 * fired all at once when it comes back. A single poll with more events than the cap sends
 * one summary instead, so nothing that happened at once is silently lost.
 */
const IN_FLIGHT = 3

/** What a state means for notifying: someone else's turn, yours, or nobody's. */
type Phase = 'busy' | 'you' | 'idle'
const phaseOf = (s: State): Phase => (s === 'working' || s === 'shell' ? 'busy' : s === 'needs' || s === 'error' ? 'you' : 'idle')

export type Event = { session: Session; kind: 'needs' | 'done' }

/** The JSON body ntfy accepts at its root URL — see https://docs.ntfy.sh/publish/#publish-as-json.
 *  JSON rather than headers because a project name or a sentence can be non-ASCII, and
 *  header values cannot carry that without RFC 2047 encoding. */
export function message(e: Event, topic: string, computer = '') {
	const s = e.session
	const title = s.distinct ? `${s.proj} (${s.distinct})` : s.proj
	// Which computer the session is on (selfComputer), so a phone that has several saved
	// opens it on THIS one. Without it the app used whichever computer was current, and a
	// tap on the PC's notification asked the Mac for a session it has never heard of.
	const click = `guildhall://session/${encodeURIComponent(s.id)}${computer ? `?computer=${computer}` : ''}`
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
 * One post standing for a poll's worth of events too many to send one by one.
 *
 * No `click`: the app opens `guildhall://session/<id>` and refuses any other link, and
 * picking one of several sessions to open would be arbitrary. Without a click, tapping
 * opens the ntfy app on the notification, which is honest about there being several.
 */
export function summary(events: Event[], topic: string) {
	const needs = events.filter((e) => e.kind === 'needs').length
	const done = events.length - needs
	const sessions = (n: number) => `${n} session${n === 1 ? '' : 's'}`
	const parts = [needs ? `${sessions(needs)} need${needs === 1 ? 's' : ''} you` : '', done ? `${needs ? done : sessions(done)} finished` : ''].filter(Boolean)
	const projects = [...new Set(events.map((e) => e.session.proj))]
	return { topic, title: parts.join(', '), message: cut(projects.join(', '), 240), priority: needs ? 4 : 3, tags: [needs ? 'bell' : 'white_check_mark'] }
}

/**
 * Whether a hostname is on this machine, this network or the tailnet.
 *
 * Names are judged by shape, not resolved: a lookup per post is a cost, and DNS can say
 * anything. Single-label names count because MagicDNS answers them (`mac-mini`); `.ts.net`
 * because that is MagicDNS's full form; `.local` because it is mDNS and so link-local.
 * Several of these are private only on the network you happen to be on — see `roaming`.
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

/**
 * Whether a private host is private only on the network this Mac is on right now.
 *
 * A LAN address, a `.local` name, or a short name some network's DNS completes all mean a
 * different machine on a café's Wi-Fi, and the post carries what a session just said.
 * They are not refused — at home they are exactly right, and people use them — but
 * whoever configured one is told once that a tailnet name stays put wherever the laptop
 * goes. Loopback and the tailnet's own ranges (100.64/10, fd7a:115c:a1e0::/48) do not move.
 */
export function roaming(host: string) {
	const h = host.replace(/^\[|\]$/g, '').toLowerCase()
	if (net.isIPv4(h)) {
		const [a, b] = h.split('.').map(Number)
		return a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 169 && b === 254)
	}
	if (net.isIPv6(h)) return h !== '::1' && !h.startsWith('fd7a:115c:a1e0:')
	return h.endsWith('.local') || (h !== '' && h !== 'localhost' && !h.includes('.'))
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

/**
 * The access token beside config.json, if there is one; never in the repo, never in
 * config.json. Refused when others can read it, rather than used and left exposed.
 *
 * Opened once and judged by the descriptor, not by a stat of the path followed by a
 * second open: between the two the name can be swapped. NOFOLLOW refuses a symlink, which
 * could point at a file somebody else controls; NONBLOCK keeps a FIFO with this name from
 * hanging the poll loop forever on open (the fstat then refuses it as not a file).
 *
 * The contents must be one line of printable ASCII. An internal newline (a CRLF file, a
 * second line pasted by accident) survives `trim()`, fetch rejects the header, and its
 * error message quotes the header — token included — into a log file. So it is refused
 * here, and the refusal never repeats what the file holds.
 */
export function token(file = path.join(path.dirname(configPath()), 'ntfy-token')): { token?: string } | { why: string } {
	const win = process.platform === 'win32'
	let fd: number
	try {
		// Windows has no O_NOFOLLOW (the constant is undefined, so the open follows links), so
		// the link is refused by looking first. Creating a symlink there needs Developer Mode or
		// an elevated token, which narrows who could race this to swap one in.
		if (win && fs.lstatSync(file).isSymbolicLink()) return { why: `${file} is a symlink; put the token in the file itself` }
		fd = fs.openSync(file, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK)
	} catch (e) {
		const code = (e as NodeJS.ErrnoException).code
		if (code === 'ENOENT') return {}
		return { why: code === 'ELOOP' ? `${file} is a symlink; put the token in the file itself` : `${file} could not be opened (${code})` }
	}
	try {
		const st = fs.fstatSync(fd)
		if (!st.isFile()) return { why: `${file} is not a regular file` }
		// Not on Windows: there `uid` is always 0, `getuid` does not exist and every file reads
		// as mode 666, so these refused every token and no notification was ever sent. What
		// keeps the file private there is where it lives — under the user's profile, whose
		// inherited ACL admits only that user, SYSTEM and Administrators.
		if (!win && st.uid !== process.getuid?.()) return { why: `${file} belongs to another user` }
		if (!win && st.mode & 0o077) return { why: `${file} is readable by other users; chmod 600 it` }
		// A token is tens of bytes; anything this size is the wrong file.
		if (st.size > 4096) return { why: `${file} is too large to be a token` }
		const t = fs.readFileSync(fd, 'utf8').trim()
		if (!t) return {}
		if (!/^[\x21-\x7e]+$/.test(t)) return { why: `${file} must be one line of printable ASCII (ntfy-token must be one line)` }
		return { token: t }
	} finally {
		fs.closeSync(fd)
	}
}

/**
 * Where the interactive room logs notification problems: `notify.log` beside config.json.
 *
 * The room owns the terminal, so a line printed there would draw over the picture, and the
 * headless and guard logs belong to their launchd services — a second writer would make
 * a room's problems read as the service's. The config directory is where the token and
 * the setting already live, so it is where someone fixing notifications is looking, and
 * GUILDHALL_CONFIG_DIR keeps tests out of the real one. Lines are already one per distinct
 * problem, so it grows slowly; past 256KB it starts over rather than growing forever.
 */
export function fileLog(file = path.join(path.dirname(configPath()), 'notify.log')) {
	return (line: string) => {
		try {
			try {
				if (fs.lstatSync(file).size > 256 * 1024) fs.unlinkSync(file)
			} catch {
				// not there yet
			}
			fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 })
			// O_NONBLOCK so a FIFO left at this path cannot hang the room on open (a regular
			// file ignores it), then refused unless it is a regular file — as token() does.
			const fd = fs.openSync(file, fs.constants.O_WRONLY | fs.constants.O_APPEND | fs.constants.O_CREAT | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK, 0o600)
			try {
				if (!fs.fstatSync(fd).isFile()) return
				// `mode` applies only on creation; see privatefile.ts.
				fs.fchmodSync(fd, 0o600)
				fs.writeSync(fd, `${new Date().toLocaleString('sv-SE').slice(0, 19)}  ${line}\n`)
			} finally {
				fs.closeSync(fd)
			}
		} catch {
			// Logging a problem must never become one.
		}
	}
}

/**
 * `worked` is whether the session was seen busy since its state last settled. A turn that
 * ends is announced from that, not from the settled state being `busy`: answering a prompt
 * and having the rest of the turn take three seconds never settles as busy, and it still
 * finished.
 *
 * `busySinceNeeds` is the same question asked since the last "needs you" went out; see
 * NEEDS_QUIET. `gone` is when the session dropped out of the poll; see GONE_GRACE.
 */
type Track = { settled: Phase | null; phase: Phase; since: number; worked: boolean; lastDone: number; lastNeeds: number; busySinceNeeds: boolean; gone: number | null }

export type Options = {
	/** The current setting, read each tick so a change on disk reaches a running process. */
	settings: () => NotifySettings | null
	/** Whether this process is the one that notifies; see the top of this file. */
	leader: () => boolean
	/** Called once per distinct problem, not per tick. */
	log: (line: string) => void
	/** This computer as a link names it (selfComputer), read per post: the port can change. */
	computer?: () => string
	tokenFile?: string
	/** Tests only: a stand-in for the network. */
	fetch?: typeof fetch
}

export class Notifier {
	private seen = new Map<string, Track>()
	private started = false
	private inFlight = 0
	private said = ''
	/** Hosts already warned about in `roaming`, so the warning is once per host, not per post. */
	private warned = new Set<string>()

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
				this.seen.set(s.id, { settled: this.started ? null : phase, phase, since: now, worked: phase === 'busy', lastDone: -Infinity, lastNeeds: -Infinity, busySinceNeeds: false, gone: null })
				continue
			}
			t.gone = null
			if (phase === 'busy') t.worked = t.busySinceNeeds = true
			if (phase !== t.phase) {
				t.phase = phase
				t.since = now
			}
			if (phase === t.settled || now - t.since < SETTLE) continue
			// Held, not dropped: inside the quiet window the prompt is left unsettled, so a
			// later poll sends it once the window has passed if it is still waiting. Settling
			// it here lost it for good — a second prompt 18 s after the first, answered at the
			// desk between two polls, then left for ten minutes, never buzzed (found in review).
			if (phase === 'you' && !t.busySinceNeeds && now - t.lastNeeds < NEEDS_QUIET) continue
			const worked = t.worked
			t.settled = phase
			t.worked = phase === 'busy'
			if (phase === 'you') {
				t.lastNeeds = now
				t.busySinceNeeds = false
				events.push({ session: s, kind: 'needs' })
			} else if (phase === 'idle' && worked && now - t.lastDone >= DONE_QUIET) {
				t.lastDone = now
				events.push({ session: s, kind: 'done' })
			}
		}
		for (const [id, t] of this.seen) {
			if (live.has(id)) continue
			t.gone ??= now
			if (now - t.gone > GONE_GRACE) this.seen.delete(id)
		}
		this.started = true
		if (events.length) this.send(events)
	}

	private say(line: string) {
		if (line === this.said) return
		this.said = line
		this.o.log(line)
	}

	/**
	 * One notification that is not about a session: a computer asking for control.
	 *
	 * Not gated on `leader()`: only the process holding the HTTP port receives a request, so
	 * exactly one process ever calls this for it. `click` is a `grantsLink`; the app refuses
	 * links it does not know, so an older app simply opens ntfy.
	 */
	alert(title: string, text: string, click: string) {
		const n = this.o.settings()
		if (!n) return
		const where = target(n)
		if ('why' in where) return this.say(`notify: not sending — ${where.why}`)
		const auth = token(this.o.tokenFile)
		if ('why' in auth) return this.say(`notify: not sending — ${auth.why}`)
		if (this.inFlight >= IN_FLIGHT) return
		this.post(where.url, auth.token, { topic: n.topic, title: cut(title, 80), message: cut(text, 240), priority: 4, tags: ['key'], click })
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
		// Counted once, before this poll's own posts: see IN_FLIGHT.
		const room = IN_FLIGHT - this.inFlight
		if (room <= 0) return this.say(`notify: ${where.url} is slow to answer; dropping events rather than queueing them`)
		const host = new URL(where.url).hostname
		if (roaming(host) && !this.warned.has(host)) {
			this.warned.add(host)
			this.o.log(`notify: ${host} is private only on the network this Mac is on now; on other Wi-Fi it is a stranger's machine. A tailnet name (.ts.net) is safer`)
		}
		const bodies = events.length <= room ? events.map((e) => message(e, n.topic, this.o.computer?.())) : [summary(events, n.topic)]
		for (const body of bodies) this.post(where.url, auth.token, body)
	}

	private post(url: string, token: string | undefined, body: object) {
		this.inFlight++
		;(this.o.fetch ?? fetch)(url, {
			method: 'POST',
			headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
			body: JSON.stringify(body),
			signal: AbortSignal.timeout(TIMEOUT),
			// Never follow: a 307/308 re-POSTs the body to wherever it points, which is
			// whatever host the redirect names — past every check `target()` made.
			redirect: 'manual',
		})
			.then(async (r) => {
				await r.body?.cancel()
				if (r.status >= 300 && r.status < 400) return this.say(`notify: ${url} answered with a redirect (${r.status}); not following it — point notify.url at the server itself`)
				if (!r.ok) return this.say(`notify: ${url} answered ${r.status}; check the topic and ntfy-token`)
				if (this.said) {
					this.said = ''
					this.o.log('notify: delivering again')
				}
			})
			// Never the error's own message. A TypeError raised before the request leaves
			// (a header fetch refuses) quotes the header, token and all, and this goes to a
			// log file. The cause's code (ECONNREFUSED, ENOTFOUND) is safe and says enough.
			.catch((err: Error & { cause?: { code?: unknown } }) => {
				const code = typeof err.cause?.code === 'string' && /^[A-Z_]+$/.test(err.cause.code) ? err.cause.code : ''
				this.say(`notify: could not reach ${url} — ${err.name === 'TimeoutError' ? 'timed out' : code || 'the request failed'}`)
			})
			.finally(() => this.inFlight--)
	}
}

/**
 * The link a control-request notification opens: the app's Control requests screen for ONE
 * computer, `guildhall://grants?computer=<host>:<port>`, host lowercased and the port always
 * written out, so the app can match it against the computers it knows without guessing a
 * default. ios/API.md §9.1 documents this exact form; the iPhone app parses it.
 *
 * SECURITY: the link is only a pointer to where to look. Approval still happens against
 * THAT computer's own `/api/grants`, with THAT computer's control password, and the code the
 * owner compares must be the one in that list — never anything carried in the link or the
 * notification, which anyone who can post to the topic could have written.
 */
export function grantsLink(host: string, port: number) {
	return `guildhall://grants?computer=${encodeURIComponent(host.toLowerCase())}:${port}`
}

/**
 * The same link as the computer being asked would write it about ITSELF: its host name's
 * first label, lowercased — which is its MagicDNS name unless it was renamed in the Tailscale
 * admin console — and the port it serves on. A name that is not a plain DNS label (a host
 * name with spaces or underscores, which Windows allows) cannot be a MagicDNS name, so rather
 * than point the app at a computer that does not exist it falls back to the bare
 * `guildhall://grants`, which opens the screen without choosing a computer.
 */
export function selfGrantsLink(hostname: string, port: number) {
	const me = selfComputer(hostname, port)
	return me ? `guildhall://grants?computer=${me}` : 'guildhall://grants'
}

/** `<host>:<port>` as a link names this computer (see selfGrantsLink), or '' when its host
 *  name cannot be a MagicDNS name. */
export function selfComputer(hostname: string, port: number) {
	const short = hostname.split('.')[0]!.toLowerCase()
	return /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(short) ? `${short}:${port}` : ''
}

/**
 * Post one notification and wait for the answer, for a command that runs once and exits
 * (`guildhall --on <host> request`) rather than the room's long-lived Notifier. The same
 * checks — `target()` for where, `token()` for the credential, no redirects — so a command
 * line cannot send anywhere the room would refuse to.
 *
 * The reason it returns is printed on a terminal, so it never carries the topic or the URL
 * (a URL can carry `?auth=`): only the host name, which is not a secret.
 */
export async function postOnce(n: NotifySettings, body: { title: string; message: string; priority: number; tags: string[]; click?: string }, o: { fetch?: typeof fetch; tokenFile?: string } = {}): Promise<{ ok: true } | { why: string }> {
	const where = target(n)
	// target() quotes an unparseable URL back; target() never quotes the topic.
	if ('why' in where) return { why: n.url ? where.why.split(n.url).join('(the configured URL)') : where.why }
	const auth = token(o.tokenFile)
	if ('why' in auth) return auth
	const host = new URL(where.url).hostname
	try {
		const r = await (o.fetch ?? fetch)(where.url, {
			method: 'POST',
			headers: { 'content-type': 'application/json', ...(auth.token ? { authorization: `Bearer ${auth.token}` } : {}) },
			body: JSON.stringify({ topic: n.topic, ...body, title: cut(body.title, 80), message: cut(body.message, 240) }),
			signal: AbortSignal.timeout(TIMEOUT),
			// As in Notifier.post: a redirect would re-POST past every check above.
			redirect: 'manual',
		})
		await r.body?.cancel()
		if (r.status >= 300 && r.status < 400) return { why: `${host} answered with a redirect; point notify.url at the server itself` }
		return r.ok ? { ok: true } : { why: `${host} answered ${r.status}; check the topic and ntfy-token` }
	} catch (err) {
		// Never the error's message: see Notifier.post.
		return { why: `could not reach ${host}${(err as Error).name === 'TimeoutError' ? ' (timed out)' : ''}` }
	}
}
