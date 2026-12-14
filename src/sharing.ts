/**
 * Who can reach the browser view, in the words a person chooses it by.
 *
 * `host` in config.json is an address to listen on: `127.0.0.1` (this computer only) or
 * `0.0.0.0` (every network it is on). Neither is what someone sharing with their own phone
 * and laptop wants, and the PC proved it: sharing was on, the view answered only the PC
 * itself, nothing said so, and reaching it took config.json edited by hand (B-17).
 *
 * So a third value, `tailscale`, is the default: listen everywhere, but drop any connection
 * that did not arrive on this computer's own loopback or Tailscale address. Your devices on
 * the tailnet get in; the rest of the home network does not. Typing was already refused
 * from anywhere but loopback or a tailnet (controlauth.ts), so this lines the view up with it.
 *
 * Judged per connection by the address it ARRIVED on (`socket.localAddress`), not by binding
 * the Tailscale address: Tailscale often comes up after a login service starts, and a
 * listener bound to an address that did not exist yet would never answer it.
 */
import os from 'node:os'

export const TAILSCALE = 'tailscale'

export type Share = 'tailscale' | 'network' | 'local'

/** The three choices, as `--share` and the menu bar name them, to the `host` they store. */
export const HOSTS: Record<Share, string> = { tailscale: TAILSCALE, network: '0.0.0.0', local: '127.0.0.1' }

/** Which choice a stored `host` is. Any other explicit address counts as `network`. */
export const shareOf = (host: string): Share =>
	host === TAILSCALE ? 'tailscale' : host === '127.0.0.1' || host === 'localhost' || host === '::1' ? 'local' : 'network'

/** The choice in words, for the room and the startup line. */
export const SHARE_WORDS: Record<Share, string> = { tailscale: 'your Tailscale devices', network: 'every network', local: 'this computer only' }

/** What to bind: Tailscale mode listens everywhere and filters in `admits`. */
export const bindAddress = (host: string) => (host === TAILSCALE ? '0.0.0.0' : host)

const bare = (a: string) => a.replace(/^::ffff:/i, '')

/** Tailscale's ranges: 100.64.0.0/10 (CGNAT) and fd7a:115c:a1e0::/48. */
export function isTailscale(addr: string): boolean {
	const a = bare(addr)
	const m = /^100\.(\d+)\./.exec(a)
	if (m) return Number(m[1]) >= 64 && Number(m[1]) <= 127
	return /^fd7a:115c:a1e0:/i.test(a)
}

const isLoopback = (addr: string) => {
	const a = bare(addr)
	return a === '::1' || a.startsWith('127.')
}

/**
 * May a connection that arrived on `local` (the address of OUR side of it) be served?
 * Everything when the host is an explicit address: the bind already chose.
 */
export function admits(host: string, local: string | undefined): boolean {
	if (host !== TAILSCALE) return true
	return !!local && (isLoopback(local) || isTailscale(local))
}

/** This computer's Tailscale IPv4 address, if Tailscale is up. */
export function tailscaleAddress(nets = os.networkInterfaces()): string | null {
	for (const list of Object.values(nets)) for (const n of list ?? []) if (n.family === 'IPv4' && isTailscale(n.address)) return n.address
	return null
}

/**
 * Where a person opens it from, and who can: for the startup line, the room and `--share`.
 * The machine name is Tailscale's MagicDNS name when it matches the host name, which it does
 * unless renamed in the admin console; the address always works.
 */
export function reachText(host: string, port: number, ts = tailscaleAddress(), name = os.hostname()): string {
	const short = name.split('.')[0]!.toLowerCase()
	if (host === TAILSCALE) {
		return ts
			? `your Tailscale devices: http://${short}:${port} or http://${ts}:${port}`
			: `your Tailscale devices, once Tailscale is connected (this computer: http://localhost:${port})`
	}
	if (host === '127.0.0.1' || host === 'localhost' || host === '::1') return `only this computer: http://localhost:${port}`
	if (host === '0.0.0.0' || host === '::') return `any device on your networks: http://${short}:${port}${ts ? ` or http://${ts}:${port}` : ''}`
	return `http://${host}:${port}`
}
