/** Pictures that share their rows, as one line of the screen. Wrapped, in equal columns;
 *  exact, each at the column the terminal put it, which it carries as its own margin. */
export function besideEachOther(each: HTMLElement[], reflow: boolean, height: number): HTMLElement {
	if (each.length === 1) return each[0]!
	const line = document.createElement('div')
	line.dataset.row = each[0]!.dataset.row
	line.style.cssText = reflow
		? `display:grid;gap:6px;grid-template-columns:repeat(${each.length},minmax(0,1fr))`
		: `position:relative;height:${height.toFixed(1)}px`
	if (!reflow) for (const el of each) el.style.cssText += ';position:absolute;top:0;left:0'
	line.append(...each)
	return line
}
