/**
 * Settings that outlive a run.
 *
 * Only things somebody would be annoyed to set twice belong here. Sharing is the
 * whole reason it exists: a network listener is not something to turn on by
 * accident or to leave on because a flag was easier to remember than to remove,
 * so the choice is explicit, persisted, and visible on screen while it is on.
 *
 * Sharing defaults to OFF. Most people watching their own sessions on their own
 * machine never want a server, and the cost of it being on unnoticed is that what
 * you are working on becomes readable by whatever else is on the network.
 */
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { DEFAULT_PORT, okPort } from './port.ts'
import { writePrivate } from './privatefile.ts'
import { TAILSCALE } from './sharing.ts'

export type Config = {
	/** serve the room over HTTP. Off unless deliberately turned on. */
	serve: boolean
	port: number
	/** 0.0.0.0 answers on the LAN and on any VPN interface; 127.0.0.1 is local
	 *  only, which is what you want when reaching it through a tunnel. */
	host: string
	/** how a project's name sits by its desks: down the side, or along the aisle */
	labels: 'vertical' | 'horizontal'
	/** read Codex sessions as well as Claude Code ones. Off by default: see
	 *  docs/codex.md for why a second harness is additive and switchable. */
	codex: boolean
	/** read Qwen Code sessions too — the agent the local Qwen4 model runs under. Off by
	 *  default for the same reason as `codex`: see docs/qwen.md. */
	qwen: boolean
	/** hold the display awake too, not just the machine. Off keeps the screen's own
	 *  sleep timer, which on battery is usually two minutes and usually locks. */
	awakeDisplay: boolean
	/**
	 * How hard to hold the machine awake. Three states, because there are three answers.
	 *
	 *  - `off`      — sleeps normally, never held
	 *  - `working`  — held while a session is working, released when the last turn ends
	 *  - `always`   — held whatever the room is doing
	 *
	 * ONE KEY RATHER THAN TWO BOOLEANS. `working` was runtime-only, so a menu bar with a
	 * single "never sleep" switch could set one of the three states and not the others —
	 * you could force it on, and you could not turn it off. A mode is what both surfaces
	 * can show completely.
	 *
	 * Orthogonal to `awakeDisplay`: holding the screen on is a separate decision, and
	 * forcing both all day is a real battery cost.
	 */
	awakeMode: 'off' | 'working' | 'always'
	/**
	 * Let a browser read a session's terminal and type into it.
	 *
	 * Its own switch, independent of `serve`, because it is a different kind of
	 * thing: sharing makes the room readable, this makes the machine writable.
	 * Anyone who holds the control token can send text to Claude Code sessions in
	 * every repository here, which reaches editing files and running commands.
	 * Off unless deliberately turned on, and refused from anywhere but loopback
	 * or a tailnet however it is configured.
	 */
	control: boolean
	/**
	 * Post to an ntfy server when a session finishes a turn or starts needing you, so a
	 * phone hears about it. `null` — off — unless deliberately configured; see notify.ts.
	 *
	 * Kept here as WRITTEN, and validated where it is used. `save()` writes back what
	 * `load()` returned, so dropping a setting this file judged wrong would erase it the
	 * next time any other switch was flipped, and the person who typed it would be left
	 * wondering where it went. The notifier refuses it instead, and says why.
	 *
	 * No token in here: config.json is the file people paste when asking for help. The
	 * access token, if the server needs one, is `ntfy-token` beside it, mode 0600.
	 */
	notify: NotifySettings | null
}

/**
 * Where to post. `url` is the ntfy server's base URL, `topic` the topic the phone
 * subscribes to. `allowPublicHost` exists so that sending session text off the tailnet is
 * a decision somebody wrote down, never a typo: without it, notify.ts refuses any host
 * that is not loopback, private, link-local, Tailscale, `.local` or a single-label name.
 */
export type NotifySettings = { url: string; topic: string; allowPublicHost?: boolean }

// Vertical needs the graphics protocol, since the plate is a rotated image; on a
// terminal without it the room falls back to horizontal on its own.
/**
 * The defaults, and the ONLY place they are declared.
 *
 * `host` was `0.0.0.0` — every interface. Combined with the headless service being
 * installed at login, that meant setting up the menu bar app quietly turned the
 * machine into a server answering on the LAN and on the tailnet, for data the user
 * had not chosen to share. `serve: false` said the opposite and was right; the host
 * default undid it the moment anything switched serving on.
 *
 * Loopback was the default after that, and it was honest but useless: on the PC,
 * sharing was switched on and answered nothing but the PC itself, the room listed
 * addresses that could not work, and reaching it took this file edited by hand (B-17).
 *
 * `tailscale` is the default now (sharing.ts): the user's own devices on their tailnet
 * reach it, the rest of the home network does not, and serving is still off until
 * someone turns it on. Typing was already limited to loopback and the tailnet.
 */
const DEFAULTS: Config = { serve: false, port: DEFAULT_PORT, host: TAILSCALE, labels: 'vertical', awakeDisplay: true, awakeMode: 'working', control: false, codex: false, qwen: false, notify: null }

/** The shape of the `notify` key, or null. Only the shape: what it points at is judged in
 *  notify.ts, where a refusal can be explained. */
const notifyOf = (raw: unknown): NotifySettings | null => {
	if (!raw || typeof raw !== 'object') return null
	const o = raw as Record<string, unknown>
	if (typeof o.url !== 'string' || typeof o.topic !== 'string') return null
	return { url: o.url, topic: o.topic, ...(o.allowPublicHost === true ? { allowPublicHost: true } : {}) }
}

/**
 * A port this program will accept, in one place.
 *
 * There were three rules: this file took 1-65535, the menu bar refused anything
 * below 1024, and the installer had its own fallback — so a port set in one surface
 * could be rejected by the next. Below 1024 needs root on macOS, so the menu bar
 * was the correct one and it is now the only one.
 */
// Re-exported, not redefined: port policy — the range, the default, and how a free
// one is found — lives in port.ts so the three surfaces that ask cannot disagree.
export { DEFAULT_PORT, PORT_MAX, PORT_MIN, okPort } from './port.ts'

/** Resolved per call so tests can redirect it; see the note in auth.ts. */
const dir = () => process.env.GUILDHALL_CONFIG_DIR || path.join(os.homedir(), '.config', 'guildhall')
const file = () => path.join(dir(), 'config.json')

export function load(): Config {
	try {
		const raw = JSON.parse(fs.readFileSync(file(), 'utf8')) as Partial<Config>
		return {
			serve: typeof raw.serve === 'boolean' ? raw.serve : DEFAULTS.serve,
			port: okPort(raw.port) ? raw.port : DEFAULTS.port,
			host: typeof raw.host === 'string' && raw.host ? raw.host : DEFAULTS.host,
			labels: raw.labels === 'horizontal' ? 'horizontal' : DEFAULTS.labels,
			awakeDisplay: typeof raw.awakeDisplay === 'boolean' ? raw.awakeDisplay : DEFAULTS.awakeDisplay,
			// `working` unless the file says otherwise: that is what every run did before
			// this key existed, and neither "never sleeps" nor "never wakes" is a state a
			// missing key should choose for somebody.
			awakeMode: raw.awakeMode === 'off' || raw.awakeMode === 'always' ? raw.awakeMode : DEFAULTS.awakeMode,
			control: raw.control === true,
			// Off unless asked for. An upgrade must not start showing sessions from a
			// second harness, and a regression in reading them must be switchable off by
			// somebody who is not reading a stack trace.
			codex: raw.codex === true,
			qwen: raw.qwen === true,
			notify: notifyOf(raw.notify),
		}
	} catch {
		return { ...DEFAULTS }
	}
}

export function save(cfg: Config) {
	try {
		writePrivate(file(), JSON.stringify(cfg, null, '\t') + '\n')
		return true
	} catch {
		return false
	}
}

export const configPath = () => file()
