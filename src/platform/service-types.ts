/**
 * What service.ts needs from a platform's login-service mechanism. The generic steps —
 * refuse a port held by something else, install, start, then wait until OUR process is the
 * listener — live in service.ts; only the mechanism differs.
 */
export type ServiceResult = { ok: true; note: string } | { ok: false; why: string }

export interface ServiceBackend {
	/** The mechanism's name, for messages. */
	what: string
	/** The installed artifact; its existence is "installed". */
	file(): string
	logFile(): string
	loaded(): boolean
	/** Write the artifact for this checkout at `root`. */
	install(root: string): ServiceResult
	/** Load it, replacing any running copy. */
	start(): ServiceResult
	/** Unload it and wait until it is gone. False when what is running could not even be
	 *  listed, so nothing was stopped — never to be reported as "stopped". */
	stop(): boolean
	/** The pid of the node process actually serving, as a string to compare with the
	 *  port listener's. */
	pid(): string | null
	/** The last exit code, or null when the mechanism keeps none. */
	lastExit(): number | null
	/** An upper bound on the wait for a listener, on top of the forty-poll limit. */
	waitMs: number
}
