import CoreText
import Foundation
import SwiftUI
import Testing

@testable import Guildhall

/// Why the screen is SwiftUI `Text` and not Core Text: measured, not guessed.
///
/// A 200x60 grid (12,000 cells, 600 styled spans in 6 styles) and a 100x50 one, each
/// timed in CPU time of the calling thread (CLAUDE.md: wall clock is meaningless
/// under load), median of 7 runs after a warm-up:
///
/// 1. build: the lines and their AttributedStrings (`TerminalRender.lines`),
/// 2. on-screen update: a hosting controller in a window gets the new lines, lays
///    out, and commits — the main-thread cost when a screen arrives,
/// 3. ImageRenderer: SwiftUI laying out AND rasterizing every line at 3x, an upper
///    bound (the ScrollView around them is UIKit and cannot be rendered off screen;
///    it adds no text work),
/// 4. Core Text: one CTLine per row drawn into a 3x bitmap — a lower bound for that
///    approach, since it does no wrapping and paints no backgrounds.
///
/// Measured in the iOS 26.1 simulator (iPhone Air) on the dev Mac, load average
/// 50-130, 2026-11-26. cpu-ms:
///
/// | case | build | update, all rows changed | update, 2 rows changed | ImageRenderer | Core Text |
/// |---|---|---|---|---|---|
/// | 200x60, 390pt, wrapped 12pt | 14.7 | 10.9 | 0.9 | 103 | 22.6 |
/// | 200x60, 390pt, exact 8pt | 12.6 | 10.5 | 0.9 | 93 | 18.5 |
/// | 200x60, 1366pt, exact 10.9pt | 16.3 | 10.1 | 0.8 | 87 | 43.7 |
/// | 100x50, 390pt, wrapped 12pt | 7.1 | 4.4 | 0.6 | 54 | 13.0 |
///
/// So: Core Text rasterizes 3-4x cheaper than SwiftUI does, but SwiftUI's cost on
/// the main thread when a screen changes is 4-11 ms with every row new and under
/// 2 ms in the common case, at most once per 2 s poll — and Text brings wrapping,
/// backgrounds, selection and VoiceOver that Core Text would have to rebuild.
/// SwiftUI Text it is. Building the 200x60 AttributedStrings measured 26-29 ms (one
/// run) while attributes were set per run; built once per style per screen it
/// measured 12-24 across four runs.
///
/// Set TEST_RUNNER_TERMINAL_PERF_OUT=<file> on the xcodebuild line to have the
/// numbers written out. The ceiling asserted here is loose on purpose: it catches
/// a doubling (a rebuild per frame, a quadratic join), not weather.
@MainActor
struct TerminalRenderPerfTests {
	static func bigGrid(columns: Int = 200, rows: Int = 60) -> TerminalGrid {
		var spans: [TerminalSpan] = []
		let words = "the quick brown fox jumps over lazy dogs while tests pass and builds stay green "
		for r in 0..<rows {
			var col = 0
			var i = 0
			while col + 20 <= columns {
				let start = words.index(words.startIndex, offsetBy: (r * 7 + i * 3) % 60)
				let text = String(words[start...].prefix(19)) + " "
				spans.append(TerminalSpan(row: r, column: col, styleID: (r + i) % 6, text: text))
				col += 20
				i += 1
			}
		}
		var styles: [Int: TerminalStyle] = [:]
		let colors = ["#D77757", "#4EBA65", "#B1B9F9", "#999999", "#CDAC08", "#0869CB"]
		for (n, c) in colors.enumerated() {
			var s = TerminalStyle(foreground: TerminalColor(css: c), background: n == 4 ? TerminalColor(css: "#333333") : nil, inverse: n == 5)
			s.bold = n == 0
			s.faint = n == 3
			styles[n] = s
		}
		return TerminalGrid(rows: rows, columns: columns, styles: styles, spans: spans, foreground: TerminalColor(css: "#E6E6E6"), background: TerminalColor(css: "#1C1C1C"))
	}

	static func cpuMS(_ body: () -> Void) -> Double {
		var a = timespec()
		var b = timespec()
		clock_gettime(CLOCK_THREAD_CPUTIME_ID, &a)
		body()
		clock_gettime(CLOCK_THREAD_CPUTIME_ID, &b)
		return Double(b.tv_sec - a.tv_sec) * 1000 + Double(b.tv_nsec - a.tv_nsec) / 1_000_000
	}

	static func median(_ runs: Int = 7, _ body: () -> Void) -> Double {
		body()
		let times = (0..<runs).map { _ in cpuMS(body) }.sorted()
		return times[runs / 2]
	}

	static func swiftUI(_ lines: [TerminalLine], _ layout: TerminalLayout, width: CGFloat) -> CGImage? {
		let view = VStack(alignment: .leading, spacing: 0) {
			ForEach(lines) { TerminalLineView(line: $0, layout: layout, foreground: nil) }
		}
		.frame(width: width, alignment: .leading)
		let r = ImageRenderer(content: view)
		r.scale = 3
		return r.cgImage
	}

	static func coreText(_ grid: TerminalGrid, size: CGFloat, width: CGFloat) -> CGImage? {
		let lineHeight = size * TerminalLayout.lineHeight
		let scale: CGFloat = 3
		let w = Int(width * scale)
		let h = Int(CGFloat(grid.rows) * lineHeight * scale)
		guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
		ctx.scaleBy(x: scale, y: scale)
		let font = CTFontCreateUIFontForLanguage(.userFixedPitch, size, nil)!
		for (r, row) in grid.spansByRow().enumerated() {
			let s = NSMutableAttributedString()
			for sp in row {
				let c = grid.styles[sp.styleID]?.foreground ?? TerminalColor(red: 1, green: 1, blue: 1)
				s.append(NSAttributedString(string: sp.text, attributes: [
					.init(kCTFontAttributeName as String): font,
					.init(kCTForegroundColorAttributeName as String): CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha),
				]))
			}
			let line = CTLineCreateWithAttributedString(s)
			ctx.textPosition = CGPoint(x: 12, y: CGFloat(h) / scale - CGFloat(r + 1) * lineHeight)
			CTLineDraw(line, ctx)
		}
		return ctx.makeImage()
	}

	struct Stack: View {
		let lines: [TerminalLine]
		let layout: TerminalLayout
		var body: some View {
			VStack(alignment: .leading, spacing: 0) {
				ForEach(lines) { TerminalLineView(line: $0, layout: layout, foreground: nil) }
			}
		}
	}

	/// What the app does on the main thread when a new screen arrives in a view that
	/// is already up: a hosting controller in a window (without one SwiftUI defers the
	/// work and the number is meaningless — measured 0.5 ms that way) gets new lines,
	/// lays out, and the transaction is committed, which is where dirty layers draw
	/// their text. Unchanged rows keep what they drew, as they do on screen.
	static func hostedUpdate(_ host: UIHostingController<Stack>, _ lines: [TerminalLine], _ layout: TerminalLayout) {
		host.rootView = Stack(lines: lines, layout: layout)
		host.view.setNeedsLayout()
		host.view.layoutIfNeeded()
		CATransaction.flush()
	}

	@Test func renderCostOfABigScreen() throws {
		var report: [String] = []
		let cases: [(String, Int, Int, Double, Bool)] = [
			("200x60 phone wrapped 390", 200, 60, 390, true),
			("200x60 phone exact 390", 200, 60, 390, false),
			("200x60 tablet exact 1366", 200, 60, 1366, false),
			("100x50 phone wrapped 390", 100, 50, 390, true),
		]
		for (name, columns, rows, width, wrapped) in cases {
			for incremental in [false, true] {
			let grid = Self.bigGrid(columns: columns, rows: rows)
			let layout = TerminalLayout(columns: grid.columns, width: width, preferWrapped: wrapped)
			var lines: [TerminalLine] = []
			let build = Self.median { lines = TerminalRender.lines(grid, wrapped: layout.wrapped) }
			// Alternate between two screens: wholly different (output scrolled), or with
			// two rows changed (a spinner and a status line — the common case while a
			// session works).
			var other = TerminalRender.lines(Self.bigGrid(columns: columns + 1, rows: rows), wrapped: layout.wrapped)
			if incremental {
				other = lines
				for r in [rows / 2, rows - 3] { other[r] = TerminalRender.lines(Self.bigGrid(columns: columns + 1, rows: rows), wrapped: layout.wrapped)[r] }
			}
			let host = UIHostingController(rootView: Stack(lines: lines, layout: layout))
			// In the host app's scene, or the window is never shown and nothing draws.
			let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
			let window = UIWindow(windowScene: scene)
			window.frame = CGRect(x: 0, y: 0, width: width, height: 2000)
			window.rootViewController = host
			window.isHidden = false
			var flip = false
			let hosted = Self.median {
				flip.toggle()
				Self.hostedUpdate(host, flip ? other : lines, layout)
			}
			window.isHidden = true
			var image: CGImage?
			let swift = Self.median { image = Self.swiftUI(lines, layout, width: width) }
			#expect(image != nil)
			let ct = Self.median { image = Self.coreText(grid, size: layout.fontSize, width: width) }
			report.append(String(format: "%@%@: font %.1fpt, build %.2f, SwiftUI on-screen update %.2f, SwiftUI ImageRenderer %.2f, Core Text build+draw %.2f (cpu-ms)", name, incremental ? " 2 rows changed" : " all rows changed", layout.fontSize, build, hosted, swift, ct))
			// Loose: 2 s polls leave a whole second for a frame; this is far under it.
			#expect(build + swift < 500, "\(name): \(build) + \(swift) cpu-ms")
			}
		}
		if let out = ProcessInfo.processInfo.environment["TERMINAL_PERF_OUT"] {
			try report.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
		}
	}
}
