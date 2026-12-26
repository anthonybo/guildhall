/**
 * ANSI text to cmux's `render_grid`. Fixtures are shaped like herdr 0.9.5's real
 * `pane read --ansi` output (every row opens with ESC[0m, rows joined by \r\n, the basic red
 * as `38;5;1`), measured on this Mac, so a passing test is about the text a host really sends.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import { ansiGrid, applySgr, cellWidth, color256, textWidth } from './ansigrid.ts'

const E = '\x1b'
const grid = (text: string, opts = {}) => ansiGrid(text, opts).render_grid
const styleOf = (g: ReturnType<typeof grid>, id: number) => g.styles.find((s) => s.id === id)

test('plain text is one span per row, in the plain style, at column 0', () => {
	const g = grid('hello\r\nworld')
	assert.equal(g.rows, 2)
	assert.equal(g.columns, 5)
	assert.deepEqual(g.row_spans, [
		{ row: 0, column: 0, style_id: 0, text: 'hello' },
		{ row: 1, column: 0, style_id: 0, text: 'world' },
	])
	assert.deepEqual(g.styles, [{ id: 0 }])
})

test('the default colors are filled in, and the caller can name its own', () => {
	assert.equal(grid('x').terminal_foreground, '#e5e5e5')
	assert.equal(grid('x').terminal_background, '#000000')
	const g = grid('x', { foreground: '#123456', background: '#abcdef' })
	assert.equal(g.terminal_foreground, '#123456')
	assert.equal(g.terminal_background, '#abcdef')
})

test('24-bit and 256-color foregrounds and backgrounds become #rrggbb', () => {
	// lifted from a real Claude Code status line read through herdr
	const g = grid(`${E}[0m${E}[38;2;215;119;87mOpus${E}[0m ${E}[1m${E}[38;5;0m${E}[48;5;115m Medium ${E}[0m`)
	const [opus, gap, medium] = g.row_spans
	assert.deepEqual(styleOf(g, opus.style_id), { id: opus.style_id, foreground: '#d77757' })
	assert.equal(gap.style_id, 0)
	assert.equal(gap.column, 4)
	assert.deepEqual(styleOf(g, medium.style_id), { id: medium.style_id, bold: true, foreground: '#000000', background: '#87d7af' })
	assert.equal(medium.column, 5)
	assert.equal(medium.text, ' Medium ')
})

test('the 256-color palette: base 16, the cube, and the gray ramp', () => {
	assert.equal(color256(1), '#cd0000')
	assert.equal(color256(15), '#ffffff')
	assert.equal(color256(16), '#000000')
	assert.equal(color256(21), '#0000ff')
	assert.equal(color256(115), '#87d7af')
	assert.equal(color256(196), '#ff0000')
	assert.equal(color256(231), '#ffffff')
	assert.equal(color256(232), '#080808')
	assert.equal(color256(245), '#8a8a8a')
	assert.equal(color256(255), '#eeeeee')
	assert.equal(color256(256), undefined)
	assert.equal(color256(-1), undefined)
})

test('the classic 30-37, 90-97, 40-47 and 100-107 codes', () => {
	assert.equal(applySgr({}, '31').foreground, '#cd0000')
	assert.equal(applySgr({}, '91').foreground, '#ff0000')
	assert.equal(applySgr({}, '44').background, '#0000ee')
	assert.equal(applySgr({}, '107').background, '#ffffff')
})

test('resets: 0 clears everything, 39/49 one color, 22/23/24/27/28/29 one attribute', () => {
	const all = applySgr({}, '1;3;4;7;8;9;31;42')
	assert.deepEqual(all, { bold: true, italic: true, underline: true, inverse: true, invisible: true, strikethrough: true, foreground: '#cd0000', background: '#00cd00' })
	assert.deepEqual(applySgr(all, '0'), {})
	assert.deepEqual(applySgr(all, ''), {}, 'ESC[m is a reset too')
	assert.equal(applySgr(all, '39').foreground, undefined)
	assert.equal(applySgr(all, '49').background, undefined)
	assert.equal(applySgr(applySgr({}, '1;2'), '22').bold, undefined)
	assert.equal(applySgr(applySgr({}, '1;2'), '22').faint, undefined)
	assert.equal(applySgr(all, '23').italic, undefined)
	assert.equal(applySgr(all, '24').underline, undefined)
	assert.equal(applySgr(all, '27').inverse, undefined)
	assert.equal(applySgr(all, '28').invisible, undefined)
	assert.equal(applySgr(all, '29').strikethrough, undefined)
	// a reset in the middle of one sequence, then a new color
	assert.deepEqual(applySgr(all, '0;32'), { foreground: '#00cd00' })
})

test('the colon form of an extended color reads like the semicolon form', () => {
	assert.equal(applySgr({}, '38:2::1:2:3').foreground, '#010203')
	assert.equal(applySgr({}, '38:5:196').foreground, '#ff0000')
})

test('a color then text then a reset splits into styled and plain spans', () => {
	const g = grid(`ab${E}[31mcd${E}[0mef`)
	assert.equal(g.row_spans.length, 3)
	assert.deepEqual(
		g.row_spans.map((s) => [s.column, s.text, styleOf(g, s.style_id)?.foreground]),
		[
			[0, 'ab', undefined],
			[2, 'cd', '#cd0000'],
			[4, 'ef', undefined],
		],
	)
})

test('the same look twice shares one style id', () => {
	const g = grid(`${E}[1mA${E}[0m B ${E}[1mC`)
	assert.equal(g.row_spans[0].style_id, g.row_spans[2].style_id)
	assert.equal(g.styles.length, 2)
})

test('a style carries over a line break, as on a terminal', () => {
	const g = grid(`${E}[32mone\r\ntwo`)
	assert.equal(g.row_spans[1].style_id, g.row_spans[0].style_id)
	assert.notEqual(g.row_spans[1].style_id, 0)
})

test('wide characters take two cells, so the span after them starts where the terminal drew it', () => {
	// herdr's own echo of `printf '\e[31m你好\e[0mX\e[7m😀\e[27mY'`, measured
	const g = grid(`${E}[0m${E}[38;5;1m你好${E}[0mX${E}[0m${E}[7m😀${E}[0mY`)
	assert.deepEqual(
		g.row_spans.map((s) => [s.column, s.text]),
		[
			[0, '你好'],
			[4, 'X'],
			[5, '😀'],
			[7, 'Y'],
		],
	)
	assert.equal(g.columns, 8)
	assert.equal(styleOf(g, g.row_spans[2].style_id)?.inverse, true)
})

test('combining marks and emoji joiners take no cell of their own', () => {
	assert.equal(textWidth('é'), 1)
	assert.equal(textWidth('👩‍💻'), 2)
	assert.equal(textWidth('a️'), 1)
	assert.equal(textWidth('ｶﾞ'), 2, 'halfwidth katakana is narrow')
	assert.equal(textWidth('Ａ'), 2, 'fullwidth Latin is wide')
	assert.equal(textWidth('한글'), 4)
	assert.equal(cellWidth(0x10eeee), 1, "kitty's picture placeholder is one cell, or pictures land in the wrong place")
	assert.equal(textWidth('─❯⏺'), 3)
	const g = grid(`é${E}[1mZ`)
	assert.equal(g.row_spans[1].column, 1)
})

test('an emoji-capable character asked for as an emoji (VS16) takes two cells, as herdr draws it', () => {
	// Each case as a herdr pane read it back: `printf 'A❤️\033[6GY'` → A, ❤️, two spaces, Y.
	assert.equal(textWidth('❤\u{fe0f}'), 2)
	assert.equal(textWidth('1\u{fe0f}'), 2)
	assert.equal(textWidth('‼\u{fe0f}'), 2)
	assert.equal(textWidth('a\u{fe0f}'), 1, 'not an emoji character: herdr keeps it one cell')
	assert.equal(textWidth('❤'), 1, 'without VS16 it is text, one cell')
	assert.equal(textWidth('👩‍❤\u{fe0f}‍👨'), 2, 'inside a joined sequence it widens nothing')
	const g = grid(`A❤\u{fe0f}  Y${E}[1mZ`)
	assert.equal(g.row_spans[1].column, 6, 'the span after it starts where herdr drew it')
	assert.equal(grid('❤\u{fe0f}\tX').row_spans[0].text, '❤\u{fe0f}      X', 'a tab stop counts it as two')
})

test('empty rows are blank rows with no spans, and the row count holds', () => {
	const g = grid('top\r\n\r\n\r\nbottom')
	assert.equal(g.rows, 4)
	assert.deepEqual(
		g.row_spans.map((s) => [s.row, s.text]),
		[
			[0, 'top'],
			[3, 'bottom'],
		],
	)
})

test('fewer lines than the terminal is tall pads with blank rows; more keeps the bottom', () => {
	assert.equal(grid('a\r\nb', { rows: 40 }).rows, 40)
	const g = grid('1\r\n2\r\n3\r\n4', { rows: 2 })
	assert.equal(g.rows, 2)
	assert.deepEqual(
		g.row_spans.map((s) => [s.row, s.text]),
		[
			[0, '3'],
			[1, '4'],
		],
	)
})

test('a trailing newline ends the last row rather than starting another', () => {
	assert.equal(grid('a\r\nb\r\n').rows, 2)
})

test('the width is the terminal width, raised to the widest line if a line is wider', () => {
	assert.equal(grid('abc', { columns: 119 }).columns, 119)
	assert.equal(grid('abcdef', { columns: 3 }).columns, 6)
	assert.equal(grid('').columns, 1, 'never zero: a client divides by it')
	assert.equal(grid('').rows, 1)
})

test('escapes that are not colors are dropped without moving a column', () => {
	// cursor moves, a window-title OSC, a charset switch, a bare ESC
	const g = grid(`a${E}[2Kb${E}]0;title${'\x07'}c${E}(Bd${E}[?25le`)
	assert.deepEqual(g.row_spans, [{ row: 0, column: 0, style_id: 0, text: 'abcde' }])
})

test('a tab is expanded to the next stop and other control bytes are dropped', () => {
	const g = grid('ab\tc\x07d')
	assert.deepEqual(g.row_spans, [{ row: 0, column: 0, style_id: 0, text: 'ab      cd' }])
})

test('spaces carrying a background are kept: they are how a bar or a selection is drawn', () => {
	const g = grid(`${E}[48;2;0;0;0m   ${E}[0m`)
	assert.equal(g.row_spans[0].text, '   ')
	assert.equal(styleOf(g, g.row_spans[0].style_id)?.background, '#000000')
})

test('the output is the JSON shape the clients read', () => {
	const out = ansiGrid(`${E}[1mx`)
	const back = JSON.parse(JSON.stringify(out))
	assert.deepEqual(Object.keys(back), ['render_grid'])
	for (const k of ['rows', 'columns', 'styles', 'row_spans', 'terminal_foreground', 'terminal_background']) assert.ok(k in back.render_grid, k)
	for (const s of back.render_grid.row_spans) assert.deepEqual(Object.keys(s).sort(), ['column', 'row', 'style_id', 'text'])
})

test('picture cells are a span of their own, whatever shares their color', () => {
	// herdr hands back one run per color, and a repainted row had its indent in the
	// picture's: "     " and the cells as one span, which no client took for a picture.
	const cells = '\u{10eeee}\u0357\u0305\u{10eeee}\u0357\u030d'
	const g = grid(`${E}[38;2;18;126;190m     ${cells}  end`)
	assert.deepEqual(
		g.row_spans.map((s) => [s.column, s.text]),
		[[0, '     '], [5, cells], [7, '  end']],
	)
	assert.equal(new Set(g.row_spans.map((s) => s.style_id)).size, 1)
})
