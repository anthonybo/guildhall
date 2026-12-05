import SwiftUI
import Testing
import UIKit

@testable import Guildhall

/// The whole screen, hosted in a window against the fixture and photographed, so
/// what it looks like can be checked by eye rather than inferred from the model.
/// Writes PNGs only when TEST_RUNNER_TERMINAL_SNAPSHOT_DIR is set on the xcodebuild
/// line; otherwise it only checks that the screen came up.
@MainActor
struct TerminalSnapshotTests {
	@Test(arguments: [UIUserInterfaceStyle.light, .dark])
	func screenComesUpFromTheFixture(_ style: UIUserInterfaceStyle) async throws {
		let backend = FakeTerminalBackend()
		let host = UIHostingController(rootView: NavigationStack {
			TerminalScreen(sessionID: FakeTerminalBackend.sessionID, title: "example-project", backend: backend)
		})
		// In the host app's scene: a window without one is never shown, and photographs
		// as blank white (it did, the first time).
		let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		window.overrideUserInterfaceStyle = style
		window.rootViewController = host
		window.isHidden = false
		defer { window.isHidden = true }
		// Until the first poll, up to 10 s, then long enough to draw. A flat 800 ms lost the
		// race twice at a load average of 143 on 12 cores (2026-12-05).
		for _ in 0..<100 where await backend.screenCalls == 0 { try await Task.sleep(for: .milliseconds(100)) }
		try await Task.sleep(for: .milliseconds(300))
		#expect(await backend.screenCalls >= 1, "it polled on appearing")
		guard let dir = ProcessInfo.processInfo.environment["TERMINAL_SNAPSHOT_DIR"] else { return }
		let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
			window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
		}
		let name = style == .dark ? "terminal-dark.png" : "terminal-light.png"
		try image.pngData()?.write(to: URL(fileURLWithPath: dir).appending(path: name))
	}
}
