import Observation
import UIKit

/// The desktop view's state (B-07 on the phone): whether it is open, the latest picture
/// of the computer's screen, and the loop that plays the next ones.
///
/// The pictures come as one film (B-51, DesktopFilm.swift), as the browser's do. A computer
/// whose guildhall is older than the film is asked for one picture at a time instead: the
/// next only when the last has arrived, and a still screen less and less often (each ask
/// costs the computer a screen read, ~12 cpu-ms measured on the PC). Either way nothing is
/// asked while the app is in the background or the view is closed, and the computer stops
/// its capture helper ten seconds after the last ask.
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
	/// This computer's guildhall has no film; until then it is asked one by one. Not for good:
	/// it may be updated while the app is open.
	@ObservationIgnored private var oneByOneUntil = Date.distantPast
	/// Seconds before a computer without the film is asked for it again.
	@ObservationIgnored var filmAgain: TimeInterval = 15
	@ObservationIgnored private var level = FilmLevel()
	/// How long the line made pictures wait, carried from one answer to the next.
	@ObservationIgnored private var slack = FilmClock().slack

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
			level = FilmLevel()
			slack = FilmClock().slack
		}
		oneByOneUntil = .distantPast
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
		// One pacer for the whole loop, so the last pictures of one answer are still shown
		// while the next is on its way. Another part of the screen is another loop.
		let part = self.part
		let line = LineWatch()
		let pacer = FilmPacer { [weak self] picture in
			guard let self else { return }
			if let part { detail = ScreenDetail(image: picture, part: part) } else { image = picture }
			note = nil
		}
		pacer.clock = FilmClock(slack: slack)
		defer {
			slack = pacer.clock.slack
			pacer.stop()
			line.stop()
		}
		while !Task.isCancelled, open, active, !halted {
			if Date.now >= oneByOneUntil {
				await play(desktop, on: pacer, over: line)
				continue
			}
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
					note = nil // unlocked, with nothing changed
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

	/// One answer of the film: until it ends, the line is lost, or something else is wanted
	/// (another size, or a level the line can carry). `run` asks again at once.
	private func play(_ desktop: DesktopAPI, on pacer: FilmPacer, over line: LineWatch) async {
		let part = self.part
		level.costly = line.costly
		let asked = ask()
		do {
			let film = try await desktop.film(screen: screen ?? 0, width: asked.width, fps: asked.fps, part: part)
			defer { film.cancel() }
			var bytes = FilmUnpacker()
			var any = false
			for try await chunk in film.chunks {
				var slow = false
				for packet in bytes.push(chunk) {
					// Measured afresh for each answer, or the two clocks would drift apart.
					if !any { pacer.clock = FilmClock(slack: pacer.clock.slack) }
					any = true
					switch packet.kind {
					case FilmPacket.picture:
						pacer.clock.came(packet.at, now: FilmPacer.now)
						// Unpacked off the main thread: drawing would do it there, on every picture.
						guard let picture = await UIImage(data: packet.body)?.byPreparingForDisplay() else { continue }
						if Task.isCancelled { return }
						pacer.add(picture, at: packet.at)
					case FilmPacket.note: note = DesktopAPI.words(String(decoding: packet.body, as: UTF8.self))
					case FilmPacket.slow: slow = true
					default: break
					}
				}
				if slow || pacer.clock.overloaded { level.lower(at: FilmPacer.now) } else { level.look(at: FilmPacer.now) }
				level.costly = line.costly
				if ask() != asked { return }
			}
			// An answer that ends with nothing in it must not be asked again in a tight loop.
			if !any { try await Task.sleep(for: .seconds(1)) }
		} catch {
			if Task.isCancelled { return }
			if case APIError.server(status: 404, _) = error {
				oneByOneUntil = Date.now + filmAgain
				return
			}
			let why = error is APIError ? error : APIError.from(transport: error)
			note = DesktopAPI.reason(why)
			if DesktopAPI.needsPerson(why) {
				halted = true
				return
			}
			try? await Task.sleep(for: .milliseconds(1500))
		}
	}

	private func ask() -> (width: Int, fps: Int) { level.ask(width: part == nil ? width : partWidth, zoomed: part != nil) }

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
