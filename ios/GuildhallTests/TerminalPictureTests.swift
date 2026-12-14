import Testing
import UIKit

@testable import Guildhall

/// A picture in the live screen arrives only as placeholder cells and the file name above
/// them; it was drawn as that name alone ("it just says name.png"). The screen now fetches
/// it by that name, as the browser does, once however often the screen is rebuilt.
@MainActor
struct TerminalPictureTests {
	@Test func aPictureIsFetchedByItsNameOnce() async throws {
		let backend = FakeTerminalBackend()
		await backend.setPicture("TEST-ONLY-shot.png", ComposerModelTests.png)
		let m = ComposerModelTests.model(backend)
		let first = try await m.pictures.image("TEST-ONLY-shot.png")
		_ = try await m.pictures.image("TEST-ONLY-shot.png")
		#expect(first.size.width > 0)
		#expect(await backend.pictureCalls == ["TEST-ONLY-shot.png"])
	}

	@Test func aNameTheServerCannotFindFails() async {
		let m = ComposerModelTests.model(FakeTerminalBackend())
		await #expect(throws: (any Error).self) { try await m.pictures.image("TEST-ONLY-missing.png") }
	}
}
