import SwiftUI
import Testing
import UIKit

@testable import Guildhall

/// The control requests screen with one request waiting and one grant live, hosted in a
/// window and photographed, as ComposerSnapshotTests does: writes a PNG only when
/// TEST_RUNNER_TERMINAL_SNAPSHOT_DIR is set, otherwise checks that it comes up.
@MainActor
struct GrantsSnapshotTests {
	@Test func requestAndGrantComeUp() async throws {
		let server = StubServer()
		let expires = (Date().timeIntervalSince1970 + 52 * 60) * 1000
		server.on(GrantsModelTests.list, GrantsModelTests.grants(pending: [GrantsModelTests.pending()], active: [GrantsModelTests.active(expires: expires)]))
		let model = GrantsModelTests.model(server)
		await model.refresh()
		let mac = Computer(name: "Mac", address: server.base.absoluteString)
		let pc = Computer(name: "PC", address: "desktop-pc:4319")
		let board = GrantsBoard(sections: [GrantsBoard.Section(computer: mac, address: server.base.absoluteString, model: model)], saved: [mac, pc])
		let settings = SettingsStore(defaults: UserDefaults(suiteName: "dev.guildhall.app.tests.\(UUID().uuidString)")!,
		                             keychain: Keychain(service: "dev.guildhall.app.tests.\(UUID().uuidString)"))
		let host = UIHostingController(rootView: NavigationStack { GrantsView(board: board) }
			.environment(AppRouter()).environment(settings))
		let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
		let window = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		window.rootViewController = host
		window.isHidden = false
		defer {
			window.isHidden = true
			model.setVisible(false)
		}
		try await Task.sleep(for: .milliseconds(600))
		// Not `model.polling`: a window made by hand in the test host never reports an
		// active scene phase, so the view rightly does not poll. GrantsModelTests has the rule.
		#expect(model.list.pending.count == 1)
		guard let dir = ProcessInfo.processInfo.environment["TERMINAL_SNAPSHOT_DIR"] else { return }
		let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
			window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
		}
		try image.pngData()?.write(to: URL(fileURLWithPath: dir).appending(path: "grants.png"))
	}
}
