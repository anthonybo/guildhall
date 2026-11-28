import Testing

@testable import Guildhall

/// Whether the session screen goes dark around its terminal: by the terminal's own
/// background, so a light terminal theme keeps the system's light bars.
struct TerminalChromeTests {
	@Test(arguments: ["#1e1e1e", "#000", "#282a36", "#002b36", "rgb(40, 44, 52)"])
	func darkBackgroundsDarkenTheScreen(_ css: String) throws {
		#expect(TerminalScreen.isDark(try #require(TerminalColor(css: css))))
	}

	@Test(arguments: ["#ffffff", "#fdf6e3", "#eeeeee", "#c0c0c0"])
	func lightBackgroundsKeepTheSystemColors(_ css: String) throws {
		#expect(!TerminalScreen.isDark(try #require(TerminalColor(css: css))))
	}

	/// The last background is remembered as CSS and read back on the next open.
	@Test(arguments: ["#1e1e1e", "#fdf6e3", "#000000"])
	func backgroundRoundTripsThroughCSS(_ css: String) throws {
		let color = try #require(TerminalColor(css: css))
		#expect(color.css == css)
		#expect(TerminalColor(css: color.css) == color)
	}

	/// Mid-gray sits right at the line, so the line is luminance and not the raw channel
	/// average: #767676 (luminance 0.181) is the first gray that counts as light.
	@Test func theLineIsMidGrayByLuminance() throws {
		#expect(TerminalScreen.isDark(try #require(TerminalColor(css: "#757575"))))
		#expect(!TerminalScreen.isDark(try #require(TerminalColor(css: "#767676"))))
	}
}
