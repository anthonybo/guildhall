import SwiftUI
import Testing
import UIKit

@testable import Guildhall

/// The office with someone in every state, light and dark, photographed so the states the
/// live tour will not have on the day (a question waiting, an error, a reader, an unread
/// finish, someone idle) are checked by eye. Writes PNGs only when
/// TERMINAL_SNAPSHOT_DIR is set, as the other snapshot tests do.
@MainActor
struct OfficeSnapshotTests {
	static func session(_ n: Int, _ state: String, proj: String, tool: String = "edit", level: Int, doing: String,
	                    unread: Bool = false, agent: String? = nil) -> Session {
		var s = Session(id: String(format: "00000000-0000-4000-8000-%012d", n))
		s.stateRaw = state
		s.name = proj
		s.proj = proj
		s.toolKind = tool
		s.level = level
		s.palette = n % 6
		s.hueShift = Double((n / 6) * 55)
		s.unread = unread
		s.doing = doing
		s.agent = agent
		s.stale = Double(n) * 240_000
		return s
	}

	/// A dozen, the most the person expects on one screen: two waiting, one error, five at
	/// work, two finished unread, two idle.
	static let sessions = [
		session(1, "needs", proj: "example-site", level: 12, doing: "Wants to run deploy.sh", unread: true),
		session(2, "needs", proj: "example-docs", level: 4, doing: "Asks: keep the old URLs?"),
		session(3, "error", proj: "example-api", level: 31, doing: "API error: overloaded"),
		session(4, "working", proj: "example-app", tool: "edit", level: 7, doing: "Editing OfficeView.swift"),
		session(5, "working", proj: "example-app", tool: "read", level: 2, doing: "Reading README.md"),
		session(6, "shell", proj: "example-tool", tool: "run", level: 52, doing: "Running npm test", agent: "codex"),
		session(7, "working", proj: "example-bot", tool: "search", level: 18, doing: "Searching for TODO"),
		session(8, "working", proj: "example-site", tool: "edit", level: 9, doing: "Editing deploy.sh"),
		session(9, "done", proj: "example-infra", level: 40, doing: "Moved the DNS records", unread: true),
		session(10, "review", proj: "example-cli", level: 23, doing: "Added --json output", unread: true),
		session(11, "parked", proj: "example-old", level: 1, doing: "Idle 3 h"),
		session(12, "parked", proj: "an-unusually-long-project", level: 8, doing: "Idle 1 d"),
	]

	/// What the person's office held when "two people doing nothing" was reported: one
	/// at work, eight parked.
	static let mostlyParked = [session(1, "working", proj: "example-app", level: 7, doing: "Editing OfficeView.swift")]
		+ (2...9).map { session($0, "parked", proj: "example-\($0)", level: $0, doing: "Idle") }

	@Test(arguments: [false, true])
	func mostlyParkedOffice(moving: Bool) async throws {
		let width: CGFloat = 393
		let room = OfficeRoom(sessions: Self.mostlyParked, width: OfficeRoom.pixels(width: width, scale: 2), scale: 2,
		                      receivedAt: nil, now: .now, active: moving)
		let host = UIHostingController(rootView: ScrollView { room.padding(.horizontal, 8) })
		let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
		let window = UIWindow(windowScene: scene)
		window.overrideUserInterfaceStyle = .dark
		window.frame = CGRect(x: 0, y: 0, width: width, height: 852)
		window.rootViewController = host
		window.isHidden = false
		defer { window.isHidden = true }
		guard let dir = ProcessInfo.processInfo.environment["TERMINAL_SNAPSHOT_DIR"] else { return }
		for shot in 0..<4 {
			try await Task.sleep(for: .milliseconds(shot == 0 ? 500 : 350))
			let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
				window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
			}
			try image.pngData()?.write(to: URL(fileURLWithPath: dir).appending(path: "office-parked-\(moving ? "moving" : "still")-\(shot).png"))
		}
	}

	@Test func officeComesUp() async throws {
		for dark in [false, true] {
			let width: CGFloat = 393
			let scale = OfficeRoom.scale(width: width)
			let room = OfficeRoom(sessions: Self.sessions, width: OfficeRoom.pixels(width: width, scale: scale), scale: scale,
			                      receivedAt: nil, now: .now, active: false)
			let page = ScrollView { room.padding(.horizontal, 8) }
				.background(Color(.systemGroupedBackground))
			let host = UIHostingController(rootView: page)
			let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
			let window = UIWindow(windowScene: scene)
			window.overrideUserInterfaceStyle = dark ? .dark : .light
			window.frame = CGRect(x: 0, y: 0, width: width, height: 852)
			window.rootViewController = host
			window.isHidden = false
			defer { window.isHidden = true }
			try await Task.sleep(for: .milliseconds(500))
			// A dozen fit an iPhone's screen under its bars (852 less about 150): the point of
			// this layout ("I was thinking I would not need to scroll").
			let size = UIHostingController(rootView: room).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
			#expect(size.height <= 700, "room height \(Double(size.height))")
			let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
				window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
			}
			#expect(image.size == window.bounds.size)
			guard let dir = ProcessInfo.processInfo.environment["TERMINAL_SNAPSHOT_DIR"] else { continue }
			try image.pngData()?.write(to: URL(fileURLWithPath: dir).appending(path: dark ? "office-dark.png" : "office.png"))
		}
	}
}
