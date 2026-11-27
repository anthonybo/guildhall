import Foundation
import Observation

/// The navigation state, one per app.
///
/// Held here rather than in a view so a deep link arriving while the app is in any
/// state lands the same way: it replaces the stack, it does not push on top of
/// whatever happened to be open.
@MainActor
@Observable
final class AppRouter {
	var path: [Route] = []
	/// The last link that was refused, so the home screen can say so instead of
	/// the tap appearing to do nothing.
	var rejectedLink: URL?

	/// Opens a `guildhall://` link. Returns whether it was understood.
	@discardableResult
	func open(_ url: URL) -> Bool {
		guard let route = DeepLink.parse(url) else {
			rejectedLink = url
			return false
		}
		rejectedLink = nil
		path = [route]
		return true
	}

	func show(_ route: Route) {
		path.append(route)
	}
}
