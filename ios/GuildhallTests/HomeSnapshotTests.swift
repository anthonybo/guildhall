import SwiftUI
import Testing
import UIKit

@testable import Guildhall

/// Every row size and every pose on one page, light and dark, photographed so the
/// states the live tour may not have on the day (a session waiting on you, an error, a
/// worker reading) are checked by eye too. Writes PNGs only when
/// TEST_RUNNER_TERMINAL_SNAPSHOT_DIR is set, as the other snapshot tests do.
@MainActor
struct HomeSnapshotTests {
	static func session(_ n: Int, _ state: String, name: String, tool: String = "edit", level: Int, unread: Bool = false,
	                    waiting: String? = nil, title: String, short: String) -> Session {
		var s = Session(id: "00000000-0000-4000-8000-00000000000\(n)")
		s.stateRaw = state
		s.name = name
		s.toolKind = tool
		s.level = level
		s.palette = n % 6
		s.hueShift = n >= 6 ? 55 : 0
		s.unread = unread
		s.waitingFor = waiting
		s.title = title
		s.short = short
		s.stale = Double(n) * 240_000
		return s
	}

	static let sessions = [
		session(1, "needs", name: "example-site", level: 12, unread: true, waiting: "permission prompt", title: "Move the site to the new host",
		        short: "Wants to run the deploy script"),
		session(2, "error", name: "example-api", level: 31, title: "Fix the flaky upload test", short: "API error: overloaded"),
		session(3, "working", name: "example-app", tool: "read", level: 7, title: "Read the parser", short: "Reading Parser.swift"),
		session(4, "shell", name: "example-tool", tool: "run", level: 52, title: "Run the full suite", short: "Running npm test"),
		session(5, "review", name: "example-docs", level: 3, unread: true, title: "Rewrite the install guide", short: "Done: 3 files changed"),
		session(6, "parked", name: "example-old", level: 20, title: "Spike the importer", short: "Left it there"),
	]

	static func row(_ s: Session) -> SessionRow {
		// The working ones active, so the animated (TimelineView) path is built too.
		SessionRow(session: s, age: s.stale.map { $0 / 1000 }, size: SessionRowSize(SessionGroup(s.state)),
		           active: s.state == .working || s.state == .shell)
	}

	/// VoiceOver hears what the row shows: the card's own reason, the unread dot, the chip.
	@Test func rowsSayWhatTheyShow() {
		let needs = Self.row(Self.sessions[0])
		let spoken = needs.spoken(StateStyle(needs.session.state))
		#expect(spoken.hasPrefix("example-site, Permission prompt, unread, level 12, Move the site to the new host"))
		let docs = Self.row(Self.sessions[4])
		let quiet = docs.spoken(StateStyle(docs.session.state))
		#expect(quiet.contains("unread") && quiet.contains("level 3"))
		let old = Self.row(Self.sessions[5])
		#expect(!old.spoken(StateStyle(old.session.state)).contains("unread"))
	}

	@Test func homeComesUp() async throws {
		for dark in [false, true] {
			let page = ScrollView {
				VStack(alignment: .leading, spacing: 12) {
					ForEach(Self.sessions) { s in
						Self.row(s)
							.background(Color(.secondarySystemGroupedBackground))
							.clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
					}
				}
				.padding(16)
			}
			.background(Color(.systemGroupedBackground))
			let host = UIHostingController(rootView: page)
			let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
			let window = UIWindow(windowScene: scene)
			window.overrideUserInterfaceStyle = dark ? .dark : .light
			window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
			window.rootViewController = host
			window.isHidden = false
			defer { window.isHidden = true }
			try await Task.sleep(for: .milliseconds(500))
			// Laid out: six rows of real height, not an empty or collapsed page. The tallest
			// card is ~90 pt and the shortest line ~50, so six fit in well under the window.
			let content = UIHostingController(rootView: VStack(spacing: 12) { ForEach(Self.sessions) { Self.row($0) } })
				.sizeThatFits(in: CGSize(width: 358, height: CGFloat.greatestFiniteMagnitude))
			#expect(content.height > 6 * 44 && content.height < 844, "page height \(Double(content.height))")
			let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
				window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
			}
			#expect(image.size == CGSize(width: 390, height: 844))
			guard let dir = ProcessInfo.processInfo.environment["TERMINAL_SNAPSHOT_DIR"] else { continue }
			try image.pngData()?.write(to: URL(fileURLWithPath: dir).appending(path: dark ? "home-rows-dark.png" : "home-rows.png"))
		}
	}
}
