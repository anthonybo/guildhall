/**
 * System usage (B-37): `GET /api/desktop/usage`, for the browser's usage window.
 *
 * Behind the terminal gate like the desktop view and the process list beside it
 * (desktop.ts `refused`): how loaded a computer is says when its owner is at it.
 */
import { Usage } from '../desktop/usage.ts'
import { refused } from './desktop.ts'
import { type Call, MIME, send } from './http.ts'

let usage: Usage | undefined

export async function usageRoute(c: Call) {
	if (refused(c)) return
	try {
		send(c.res, 200, MIME['.json'], JSON.stringify(await (usage ??= new Usage()).read()))
	} catch (e) {
		send(c.res, 503, MIME['.json'], JSON.stringify({ error: e instanceof Error ? e.message : 'could not read system usage' }))
	}
}
