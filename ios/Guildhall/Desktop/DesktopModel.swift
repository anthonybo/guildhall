import Observation
import UIKit

/// The desktop view's state (B-07 on the phone): whether it is open, the latest picture
/// of the computer's screen, and the loop that fetches the next one.
///
/// The same rules as the browser's (web/desktop.ts), for the same reasons: the next
/// picture is asked for only when the last has arrived, so a slow connection gets fewer
/// rather than a queue; a still screen is asked less and less often (each ask costs the
/// computer a screen read, ~12 cpu-ms measured on the PC); nothing is asked while the
/// app is in the background or the view is closed, and the computer stops its capture
/// helper ten seconds after the last ask.
@MainActor
@Observable
final class DesktopModel {
	private(set) var open = false
	/// Full screen, pinch-zoomable, instead of the floating card.
	var expanded = false {
		didSet { if !expanded { part = nil; detail = nil } }
	}
	private(set) var image: UIImage?
	/// The part being looked at while zoomed in, at the computer's own pixels, laid over
	/// `image` (B-40). A zoom used to stretch the one picture, which is where the blur was.
	private(set) var detail: ScreenDetail?
	/// Why there is no picture, in words, or nil.
	private(set) var note: String?
	/// A refused or missing password: polling has stopped until Try again.
	private(set) var halted = false
	private(set) var screens: [DesktopAPI.Screen] = []
	/// -1 is every screen side by side.
	private(set) var screen: Int?

	@ObservationIgnored private var api: GuildhallAPI?
	@ObservationIgnored private var loop: Task<Void, Never>?
	@ObservationIgnored private var etag: String?
	@ObservationIgnored private var still = 0
	@ObservationIgnored private var active = true
	/// Pixels wide to ask for: the card's or the full screen's, times the display scale.
	@ObservationIgnored var width = 640
	/// The part of the screen in sight while zoomed in; nil when all of it is.
	@ObservationIgnored private var part: CGRect?
	/// Pixels wide the phone can show of `part`.
	@ObservationIgnored private var partWidth = 0
	/// The server is older than parts of a screen: ask for all of it, as large as it goes.
	@ObservationIgnored private var wholeOnly = false
	nonisolated static let widest = 3840

	nonisolated static let gap: Duration = .milliseconds(500)
	nonisolated static let gapFull: Duration = .milliseconds(300)
	nonisolated static let gapStillMax: Duration = .seconds(2)

	/// The wait before the next ask: doubling with each unchanged answer, to a ceiling.
	nonisolated static func wait(still: Int, full: Bool) -> Duration {
		let base = full ? gapFull : gap
		return min(gapStillMax, base * (1 << min(still, 4)))
	}

	/// Opens the view for `api`'s computer, or switches it there.
	func show(_ api: GuildhallAPI) {
		if self.api !== api {
			self.api = api
			image = nil
			screens = []
			screen = nil
			etag = nil
			part = nil
			detail = nil
			wholeOnly = false
		}
		open = true
		start()
	}

	func close() {
		open = false
		expanded = false
		stop()
	}

	/// The app went to the background, or came back.
	func setActive(_ now: Bool) {
		active = now
		now ? start() : stop()
	}

	func pick(_ screen: Int) {
		self.screen = screen
		// Another screen starts fitted, not zoomed into where the last one was.
		image = nil
		part = nil
		detail = nil
		UserDefaults.standard.set(screen, forKey: Self.screenKey)
		refetch()
	}

	/// The person zoomed or moved: fetch that part in full detail, `pixels` wide. The last
	/// part stays up until the new one arrives; nil (zoomed out) drops it.
	func look(at part: CGRect?, pixels: Int) {
		guard expanded, part != self.part else { return }
		self.part = part
		partWidth = pixels
		if part == nil { detail = nil }
		refetch()
	}

	/// Full screen is `size` points: ask for its longer side in pixels. A view not laid out
	/// yet has no size, and is ignored rather than asked for as nothing.
	func fill(_ size: CGSize, scale: CGFloat) {
		let now = Int(max(size.width, size.height) * scale)
		guard now > 0, now != width else { return }
		width = now
		refetch()
	}

	/// A new size: the next answer must be a picture, not "unchanged".
	func refetch() {
		etag = nil
		still = 0
		stop()
		start()
	}

	/// Try again after a refused password: one request, as everywhere (API.md §0.3).
	func retry() async {
		await api?.retry()
		halted = false
		note = nil
		start()
	}

	private static let screenKey = "desktopScreen"

	private func start() {
		guard open, active, !halted, loop == nil, let api else { return }
		loop = Task { [weak self] in await self?.run(DesktopAPI(api)) }
	}

	private func stop() {
		loop?.cancel()
		loop = nil
	}

	private func run(_ desktop: DesktopAPI) async {
		if screens.isEmpty { await loadScreens(desktop) }
		while !Task.isCancelled, open, active, !halted {
			let part = wholeOnly ? nil : self.part
			let width = part != nil ? partWidth : self.part != nil ? Self.widest : self.width
			do {
				let frame = try await desktop.frame(screen: screen ?? 0, width: width, part: part, etag: etag)
				// Replaced while this was on its way (a new size, part or screen): its picture
				// and etag belong to the old request.
				if Task.isCancelled { return }
				switch frame {
				case .unchanged:
					still += 1
				case .changed(let data, let tag, let cropped):
					still = 0
					etag = tag
					if part != nil, !cropped {
						wholeOnly = true
						etag = nil
						continue
					}
					if let picture = UIImage(data: data) {
						if let part { detail = ScreenDetail(image: picture, part: part) } else { image = picture }
					}
					note = nil
				}
			} catch {
				if Task.isCancelled { return }
				note = DesktopAPI.reason(error)
				if DesktopAPI.needsPerson(error) {
					halted = true
					break
				}
			}
			try? await Task.sleep(for: Self.wait(still: still, full: expanded))
		}
		// A canceled loop has already been replaced; clearing it would orphan the new one.
		if !Task.isCancelled { loop = nil }
	}

	private func loadScreens(_ desktop: DesktopAPI) async {
		guard let list = try? await desktop.screens() else { return }
		screens = list
		// The one chosen last time if it is still there; else the main screen (Windows
		// numbers its screens its own way: on the PC the main one is 2, not 0).
		let saved = UserDefaults.standard.object(forKey: Self.screenKey) as? Int
		if let saved, saved == -1 || list.contains(where: { $0.i == saved }) {
			screen = saved
		} else {
			screen = list.first(where: \.primary)?.i ?? list.first?.i ?? 0
		}
	}
}
