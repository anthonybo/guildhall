/**
 * The buttons' side of the desktop view and the process list: the windows themselves
 * are web/desk.js, a separate bundle fetched the first time either button is pressed.
 * A phone downloads web/app.js on every visit and has a size budget
 * (tools/check-perf.mjs); views most visits never open should not spend it.
 */

/** The monitor mark, as drawn in the page header (index.html #deskbtn). */
export const DESK_ICON =
	'<svg viewBox="0 0 16 16" width="15" height="15" shape-rendering="crispEdges" aria-hidden="true" fill="currentColor"><rect x="1" y="2" width="14" height="1"/><rect x="1" y="10" width="14" height="1"/><rect x="1" y="2" width="1" height="9"/><rect x="14" y="2" width="1" height="9"/><rect x="7" y="11" width="2" height="2"/><rect x="4" y="13" width="8" height="1"/></svg>'
/** A list with bullets, on the same grid (index.html #procbtn). */
export const PROCS_ICON =
	'<svg viewBox="0 0 16 16" width="15" height="15" shape-rendering="crispEdges" aria-hidden="true" fill="currentColor"><rect x="2" y="3" width="2" height="2"/><rect x="6" y="3" width="8" height="2"/><rect x="2" y="7" width="2" height="2"/><rect x="6" y="7" width="8" height="2"/><rect x="2" y="11" width="2" height="2"/><rect x="6" y="11" width="8" height="2"/></svg>'
/** Three bars of different heights (index.html #usagebtn). */
export const USAGE_ICON =
	'<svg viewBox="0 0 16 16" width="15" height="15" shape-rendering="crispEdges" aria-hidden="true" fill="currentColor"><rect x="2" y="9" width="3" height="5"/><rect x="7" y="3" width="3" height="11"/><rect x="12" y="6" width="3" height="8"/></svg>'

type Desk = { toggleDesktop: () => void; toggleProcs: () => void; toggleUsage: () => void }
let loading: Promise<Desk> | undefined

const load = () => {
	// A variable, not a literal: esbuild leaves it alone instead of folding desk.ts
	// back into this bundle.
	const url = '/desk.js'
	loading ??= import(url) as Promise<Desk>
	return loading.catch((e) => {
		loading = undefined
		throw e
	})
}

/** Whether each is open lives on its buttons (aria-expanded), which desk.js keeps in
 *  step, so nothing here needs the module to answer. */
export const toggleDesktop = () => void load().then((m) => m.toggleDesktop(), () => {})
export const toggleProcs = () => void load().then((m) => m.toggleProcs(), () => {})
export const toggleUsage = () => void load().then((m) => m.toggleUsage(), () => {})
export const usageOpen = () => document.querySelector('#usagebtn')?.getAttribute('aria-expanded') === 'true'
export const desktopOpen =() => document.querySelector('#deskbtn')?.getAttribute('aria-expanded') === 'true'
export const procsOpen = () => document.querySelector('#procbtn')?.getAttribute('aria-expanded') === 'true'
