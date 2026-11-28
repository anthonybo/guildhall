import SwiftUI

/// The few colors that are guildhall's own rather than the system's. Everything else is a
/// semantic system color, so dark mode and increased contrast come for free.
enum Theme {
	/// The browser's `--color-gold`: the app's tint. In the asset catalog, darker in light
	/// mode (#8A6100, 5.5:1 on white) and the browser's own #FFD65C in dark.
	static let gold = Color("AccentColor")
	/// The browser's `--color-you`: what you wrote, as against what Claude wrote. #B0146C in
	/// light mode (6.6:1 on white), #FF79C6 in dark.
	static let you = Color("YouColor")

	/// The corner of every card the app draws itself, matched to the system's inset-grouped
	/// sections so home and Settings read as one app. 26 on iOS 26, measured from a Settings
	/// section in the simulator (a fitted circle of about 80 px at 3x); 10 before it, the
	/// long-standing grouped radius. Three different radii (14, 16, 18) were in use before.
	static var cardRadius: CGFloat {
		if #available(iOS 26, *) { 26 } else { 10 }
	}

	/// A shape inset `padding` inside a card: concentric with its corner, so the two curves
	/// run parallel instead of the inner one looking pinched.
	static func innerRadius(padding: CGFloat) -> CGFloat {
		max(4, cardRadius - padding)
	}
}
