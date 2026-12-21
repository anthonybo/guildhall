/**
 * The desktop buttons' side of the desktop view: everything else (the window, the
 * process list) is web/desk.js, a separate bundle fetched the first time a button is
 * pressed. A phone downloads web/app.js on every visit and has a size budget
 * (tools/check-perf.mjs); a view most visits never open should not spend it.
 */

/** The monitor mark, as drawn in the page header (index.html #deskbtn). */
export const DESK_ICON =
	'<svg viewBox="0 0 16 16" width="15" height="15" shape-rendering="crispEdges" aria-hidden="true" fill="currentColor"><rect x="1" y="2" width="14" height="1"/><rect x="1" y="10" width="14" height="1"/><rect x="1" y="2" width="1" height="9"/><rect x="14" y="2" width="1" height="9"/><rect x="7" y="11" width="2" height="2"/><rect x="4" y="13" width="8" height="1"/></svg>'

type Desk = { toggleDesktop: (open?: boolean) => void }
let loading: Promise<Desk> | undefined

/** Open or close the window. Whether it is open lives on the buttons (aria-expanded),
 *  which desk.js keeps in step, so nothing here needs the module to answer. */
export function toggleDesktop() {
	// A variable, not a literal: esbuild leaves it alone instead of folding desk.ts
	// back into this bundle.
	const url = '/desk.js'
	loading ??= import(url) as Promise<Desk>
	loading.then((m) => m.toggleDesktop()).catch(() => (loading = undefined))
}

export const desktopOpen = () => document.querySelector('#deskbtn')?.getAttribute('aria-expanded') === 'true'
