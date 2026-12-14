import Foundation
import Observation
import UserNotifications

/// Control requests waiting on any saved computer, read from the home screen, so one is
/// seen without opening Settings › Control requests. Before this, a request was visible
/// only there and in an ntfy notification in another app.
///
/// One `GrantsModel` per computer that has its passcode and control password, each over
/// that computer's shared `GuildhallAPI` (`Connections`), so it shares that computer's
/// refusal latch with the terminal, the history and the Control requests screen: a
/// refused password stops this computer here too, and nothing here sends it again until
/// someone presses Try again or changes it.
///
/// Polls only while the app is in front AND the home screen is on top. The Control
/// requests screen reads every 5 s on its own, so it is paused under that rather than
/// doubling the reads; it reads at once when the home screen comes back.
@MainActor @Observable
final class GrantsWatcher {
	struct Watched: Identifiable {
		var computer: Computer
		let link: Connection
		let model: GrantsModel
		var id: UUID { computer.id }
	}

	/// One request on one computer: a line of the banner.
	struct Line: Identifiable, Equatable {
		let computer: Computer
		let request: PendingGrant
		var id: String { "\(computer.id.uuidString) \(request.id)" }
	}

	/// Twice the screen's 5 s: a request waits 5 minutes on the computer, and this runs
	/// whenever the sessions list is open, which is most of the time the app is.
	static let interval: Duration = .seconds(10)
	/// Banner lines before "and N more": a fourth line pushes the sessions off a small phone.
	static let shownLines = 3

	private(set) var watched: [Watched] = []
	@ObservationIgnored private var visible = false
	@ObservationIgnored private var active = false
	@ObservationIgnored private let make: @MainActor (Connection) -> GrantsModel
	@ObservationIgnored private let setBadge: @Sendable (Int) async -> Void
	/// The app icon's count as last set from here, so it is set only when it changes.
	@ObservationIgnored private var badged: Int?

	init(make: @escaping @MainActor (Connection) -> GrantsModel,
	     setBadge: @escaping @Sendable (Int) async -> Void = GrantsWatcher.appIconBadge) {
		self.make = make
		self.setBadge = setBadge
	}

	/// The app's: every model on its computer's shared API.
	convenience init(connections: Connections) {
		self.init { link in GrantsModel(api: GrantsAPI(connections.api(link)), interval: GrantsWatcher.interval) }
	}

	// MARK: What is watched

	/// The computers to read, as `SettingsStore.grantConnections` lists them: only those
	/// with both codes, so a half-set-up computer is never sent anything. A computer whose
	/// address or codes are unchanged keeps its model, its last list and its latch.
	func watch(_ computers: [(Computer, Connection)]) {
		var next: [Watched] = []
		for (computer, link) in computers {
			if var held = watched.first(where: { $0.id == computer.id && $0.link == link }) {
				held.computer = computer
				next.append(held)
			} else {
				next.append(Watched(computer: computer, link: link, model: make(link)))
			}
		}
		let kept = Set(next.map { ObjectIdentifier($0.model) })
		for w in watched where !kept.contains(ObjectIdentifier(w.model)) { w.model.stop() }
		watched = next
		follow()
	}

	/// The home screen came on top, or went under another screen.
	func setVisible(_ visible: Bool) {
		let was = self.visible
		self.visible = visible
		follow(rearming: visible && !was)
	}

	/// The app came to the front or left it.
	func setActive(_ active: Bool) {
		let was = self.active
		self.active = active
		follow(rearming: active && !was)
	}

	private func follow(rearming: Bool = false) {
		for w in watched {
			w.model.setActive(active)
			w.model.setVisible(visible)
		}
		// Coming back is the moment to notice that a refusal was dealt with elsewhere.
		// Only then, never on a timer: `rearm` sends nothing while the latch is still set.
		guard rearming, visible, active else { return }
		for w in watched where w.model.halted {
			let model = w.model
			Task { await model.rearm() }
		}
	}

	/// Whether any computer is being read now.
	var polling: Bool { watched.contains { $0.model.polling } }

	// MARK: What it shows

	/// Every waiting request, the computer in use first. A stopped computer shows none:
	/// its last list is from before the refusal, and nothing has checked it since.
	var lines: [Line] {
		watched.flatMap { w in
			w.model.halted ? [] : w.model.list.pending.map { Line(computer: w.computer, request: $0) }
		}
	}

	var count: Int { lines.count }

	/// The banner's lines, at most `shownLines`, and how many more there are.
	var banner: (shown: [Line], more: Int) {
		let all = lines
		return (Array(all.prefix(Self.shownLines)), max(0, all.count - Self.shownLines))
	}

	/// Where a line's tap goes: Control requests showing only that computer, the same
	/// screen the notification's link opens.
	static func route(for line: Line) -> Route {
		.grants(line.computer.hostPort)
	}

	/// What the banner says for one request. The code comes from the computer's own list.
	static func words(for line: Line) -> String {
		"\(line.computer.displayName): a computer asks for control — code \(line.request.code)"
	}

	// MARK: The app icon

	/// Sets the app icon's number to `count` if it changed since the last time.
	func publishBadge() async {
		let count = count
		guard count != badged else { return }
		badged = count
		await setBadge(count)
	}

	/// Only where notifications are already allowed with badges: the app never asks for
	/// permission just for this, and without it there is nothing to set.
	nonisolated static func appIconBadge(_ count: Int) async {
		let center = UNUserNotificationCenter.current()
		let settings = await center.notificationSettings()
		let allowed: Set<UNAuthorizationStatus> = [.authorized, .provisional, .ephemeral]
		guard allowed.contains(settings.authorizationStatus), settings.badgeSetting == .enabled else { return }
		try? await center.setBadgeCount(count)
	}
}
