/** Taking you to a session's tab: ⏎ on a row, or a digit for the tab itself. */
import { type HostName, firstHost, hostOf } from '../terminal/index.ts'

/**
 * Bring a tab to the front by its POSITION, the number the user sees, in the session's own
 * host — or the first host, for a digit, which names no session. A host that cannot bring
 * a tab forward is simply not asked; the key does nothing, as it did without cmux.
 */
export function jump(position: number, host?: HostName) {
	void (hostOf(host) ?? firstHost()).jump?.(position)
}
