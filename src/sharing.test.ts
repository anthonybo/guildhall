/**
 * Who can reach the browser view. The default is the user's Tailscale devices: on the PC,
 * sharing answered only the PC itself and reaching it took config.json edited by hand (B-17).
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import net from 'node:net'
import os from 'node:os'
import { admits, bindAddress, isTailscale, reachText, shareOf, TAILSCALE } from './sharing.ts'
import { createServer } from './serve.ts'

test('Tailscale mode serves loopback and Tailscale addresses, and nothing else', () => {
	for (const ok of ['127.0.0.1', '::1', '::ffff:127.0.0.1', '100.101.102.103', '::ffff:100.66.0.9', 'fd7a:115c:a1e0::1']) assert.equal(admits(TAILSCALE, ok), true, ok) // allow-personal: invented fixture addresses
	for (const no of ['192.168.0.50', '10.0.0.5', '100.63.255.255', '100.128.0.1', 'fe80::1', '', undefined]) assert.equal(admits(TAILSCALE, no), false, String(no))
	// An explicit address already chose by binding.
	assert.equal(admits('0.0.0.0', '192.168.0.50'), true)
})

test('the three choices, as stored and as bound', () => {
	assert.equal(shareOf(TAILSCALE), 'tailscale')
	assert.equal(shareOf('0.0.0.0'), 'network')
	assert.equal(shareOf('127.0.0.1'), 'local')
	assert.equal(bindAddress(TAILSCALE), '0.0.0.0')
	assert.equal(bindAddress('127.0.0.1'), '127.0.0.1')
	assert.equal(isTailscale('100.64.0.1'), true) // allow-personal: the range's first address, not a machine
	assert.equal(isTailscale('100.127.255.254'), true) // allow-personal: the range's last address, not a machine
})

test('where to open it is said in words, with an address that will answer', () => {
	assert.equal(reachText(TAILSCALE, 4319, '100.101.102.103', 'TEST-ONLY-PC'), 'your Tailscale devices: http://test-only-pc:4319 or http://100.101.102.103:4319') // allow-personal: invented fixture address
	assert.match(reachText(TAILSCALE, 4319, null, 'pc'), /once Tailscale is connected/)
	assert.equal(reachText('127.0.0.1', 4319, null, 'pc'), 'only this computer: http://localhost:4319')
})

// A home-network address of this machine, if it has one: a connection that arrives there
// must be hung up on in Tailscale mode, and served when the choice is the whole network.
const lan = Object.values(os.networkInterfaces())
	.flat()
	.find((n) => n && n.family === 'IPv4' && !n.internal && !isTailscale(n.address))?.address

async function answered(host: string, to: string): Promise<boolean> {
	const server = createServer({ port: 0, host, codex: () => false, demo: true, control: () => false })
	await new Promise<void>((r) => server.listen(0, bindAddress(host), r))
	const port = (server.address() as net.AddressInfo).port
	try {
		return await new Promise<boolean>((done) => {
			const s = net.connect(port, to, () => s.write('GET / HTTP/1.0\r\n\r\n'))
			s.once('data', () => (s.destroy(), done(true)))
			s.once('close', () => done(false))
			s.once('error', () => done(false))
		})
	} finally {
		server.close()
	}
}

test('a real server in Tailscale mode answers this computer', async () => {
	assert.equal(await answered(TAILSCALE, '127.0.0.1'), true)
})

test('and hangs up on the home network, which the whole-network choice serves', { skip: lan ? false : 'no home-network address on this machine' }, async () => {
	assert.equal(await answered(TAILSCALE, lan!), false)
	assert.equal(await answered('0.0.0.0', lan!), true)
})
