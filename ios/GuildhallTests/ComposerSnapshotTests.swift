import SwiftUI
import Testing
import UIKit

@testable import Guildhall

/// The message box with the slash menu open and a picture attached, hosted in a window
/// and photographed, so how it looks is checked by eye. Writes a PNG only when
/// TEST_RUNNER_TERMINAL_SNAPSHOT_DIR is set on the xcodebuild line, as
/// TerminalSnapshotTests does; otherwise it only checks that it comes up.
@MainActor
struct ComposerSnapshotTests {
	@Test func menuAndChipComeUp() async throws {
		let m = ComposerModelTests.model(FakeTerminalBackend())
		m.composer.attach { ComposerModelTests.png }
		try await ComposerModelTests.until("attached") { !m.composer.busy }
		// Set without `draftChanged`, which would drop the chip whose path this replaces:
		// the picture is of both at once, which typing could not produce.
		m.draft = "/e"
		await m.composer.loadCommands()
		let host = UIHostingController(rootView: VStack(spacing: 0) {
			Color.black
			TerminalComposer(model: m)
		})
		let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		window.rootViewController = host
		window.isHidden = false
		defer { window.isHidden = true }
		try await Task.sleep(for: .milliseconds(600))
		#expect(m.composer.menu(for: m.draft)?.count == 4)
		guard let dir = ProcessInfo.processInfo.environment["TERMINAL_SNAPSHOT_DIR"] else { return }
		let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
			window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
		}
		try image.pngData()?.write(to: URL(fileURLWithPath: dir).appending(path: "composer.png"))
	}
}
