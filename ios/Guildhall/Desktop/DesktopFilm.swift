import Network
import UIKit

/// The parts of the desktop film (B-51) that need no view: taking the bytes apart, when a
/// picture is due, and what to ask for. The browser's web/filmclock.ts and web/film.ts do
/// the same; the numbers are theirs, and were measured there (B-50).

/// One packet of `/api/desktop/stream` (API.md).
struct FilmPacket: Equatable, Sendable {
	static let picture: UInt8 = 1, note: UInt8 = 3, slow: UInt8 = 4
	let kind: UInt8
	/// When it was taken, in ms on the computer's clock.
	let at: Double
	let body: Data
}

/// Puts packets together from chunks that end anywhere.
struct FilmUnpacker {
	private static let head = 13
	private var have = Data()

	mutating func push(_ chunk: Data) -> [FilmPacket] {
		have.append(chunk)
		var out: [FilmPacket] = []
		var from = have.startIndex
		while have.endIndex - from >= Self.head {
			let long = Int(have[from ..< from + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
			let end = from + Self.head + long
			guard end <= have.endIndex else { break }
			let at = Double(bitPattern: have[from + 4 ..< from + 12].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
			out.append(FilmPacket(kind: have[from + 12], at: at, body: Data(have[from + Self.head ..< end])))
			from = end
		}
		// Copied, so indexes start at 0 again and the pictures handed out are let go.
		if from > have.startIndex { have = Data(have[from...]) }
		return out
	}
}

/// Pictures are shown at the pace they were taken, a moment later: the network brings them
/// in bunches, and showing each as it lands is what a stutter is. The moment (`slack`) is
/// only as long as the line needs.
///
/// The two clocks are never compared: `offset` is the smallest difference seen between
/// them, the quickest way here, and everything is measured against that.
struct FilmClock {
	private(set) var slack: Double
	private var offset = Double.infinity
	private var late = 0

	/// `slack`: what the line needed so far, when a film goes on in a new answer.
	init(slack: Double = 90) { self.slack = slack }

	/// A picture taken at `at` (the computer's clock) landed at `now` (this one's), in ms.
	mutating func came(_ at: Double, now: Double) {
		let took = now - at
		offset = min(offset, took)
		let behind = took - offset
		late = behind > 700 ? late + 1 : 0
		// Longer at once, shorter again slowly.
		slack = min(260, max(40, behind + 25 > slack ? behind + 25 : slack - 0.15))
	}

	/// Pictures taken up to here are due.
	func due(_ now: Double) -> Double { now - offset - slack }

	/// One late picture is weather; this many in a row is a line that cannot carry it.
	var overloaded: Bool { late >= 15 }
}

/// What to ask for on this line: lowered when it cannot keep up, and tried again after a
/// while, twice as long each time that fails.
struct FilmLevel: Equatable {
	private static let steps: [(part: Double, fps: Int, zoomedFps: Int)] = [(1, 24, 24), (0.7, 20, 15), (0.5, 16, 10), (0.35, 10, 5)]
	private var step = 0
	private var better = 90_000.0
	private var lowered = 0.0
	/// On cellular or a hotspot, where data costs money: always the smallest, which is
	/// about what the one-by-one pictures used (full screen would be 7 MB/s at the largest).
	var costly = false

	private var now: Int { costly ? Self.steps.count - 1 : step }

	/// Zoomed in, someone is reading: fewer pictures, never blurrier ones (B-40).
	func ask(width: Int, zoomed: Bool) -> (width: Int, fps: Int) {
		let s = Self.steps[now]
		let wide = zoomed ? Double(width) : Double(width) * s.part
		// The computer makes pictures in steps of 160 px; asking in the same steps keeps a
		// card being pinched from asking anew for every pixel.
		return (Int((wide / 160).rounded(.up)) * 160, zoomed ? s.zoomedFps : s.fps)
	}

	mutating func lower(at time: Double) {
		guard step < Self.steps.count - 1 else { return }
		step += 1
		lowered = time
	}

	/// Time has passed: maybe the line is better now.
	mutating func look(at time: Double) {
		guard step > 0, time - lowered > better else { return }
		step -= 1
		lowered = time
		better *= 2
	}
}

/// Hands each picture over when it is due, in step with the display. Paused, and costing
/// nothing, while there is none to show.
@MainActor
final class FilmPacer: NSObject {
	var clock = FilmClock()
	private var held: [(at: Double, image: UIImage)] = []
	private var link: CADisplayLink?
	private let show: (UIImage) -> Void
	/// Decoded pictures held at once; each is the whole screen, uncompressed.
	private static let most = 8

	init(show: @escaping (UIImage) -> Void) { self.show = show }

	nonisolated static var now: Double { CACurrentMediaTime() * 1000 }

	func add(_ image: UIImage, at: Double) {
		held.append((at, image))
		if held.count > Self.most { held.removeFirst() }
		if link == nil {
			// The link keeps its target alive until `stop`.
			link = CADisplayLink(target: self, selector: #selector(tick))
			link?.add(to: .main, forMode: .common)
		}
		link?.isPaused = false
	}

	func stop() {
		link?.invalidate()
		link = nil
		held = []
	}

	@objc private func tick() {
		let due = clock.due(Self.now)
		let ready = held.prefix { $0.at <= due }.count
		if ready > 0 {
			show(held[ready - 1].image)
			held.removeFirst(ready)
		}
		if held.isEmpty { link?.isPaused = true }
	}
}

/// Whether the line costs money (cellular, a personal hotspot). Watched only while a film runs.
@MainActor
final class LineWatch {
	private(set) var costly = false
	private let monitor = NWPathMonitor()

	init() {
		monitor.pathUpdateHandler = { path in
			let costly = path.isExpensive || path.usesInterfaceType(.cellular)
			Task { @MainActor [weak self] in self?.costly = costly }
		}
		monitor.start(queue: .main)
		costly = monitor.currentPath.isExpensive
	}

	func stop() { monitor.cancel() }
}
