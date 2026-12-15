import Foundation
import Testing

@testable import Guildhall

/// The terminal's retry, key order, stopping mid-read and leaving the screen, against
/// `FakeTerminalBackend` and, for the refusal latch, the real `ControlBackend` over a
/// stub server.
@MainActor
struct TerminalLifecycleTests {
	static func model(_ backend: FakeTerminalBackend) -> TerminalModel { TerminalModelTests.model(backend) }

	static func until(_ what: Comment, _ done: () async -> Bool) async throws {
		for _ in 0..<200 { if await done() { break }; try await Task.sleep(for: .milliseconds(10)) }
		#expect(await done(), what)
	}

	// MARK: Try again

	/// Control turned off on the Mac latches a refusal in `GuildhallAPI`. The person turns
	/// it back on and taps Try again: that tap must reach the server, exactly once. It
	/// used to hit the latch and fail without sending, forever.
	@Test func tryAgainReachesTheServerAfterControlOff() async throws {
		let server = StubServer()
		server.on("GET /api/screen", .json(403, #"{"error":"control is off"}"#), .json(200, "{}"))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let model = TerminalModel(sessionID: "starting-42", backend: ControlBackend(control: ControlAPI(api)))
		model.start()
		try await Self.until("halted") { model.halted }
		#expect(server.requests("GET /api/screen").count == 1)

		// Coming back to the foreground is not the person asking: nothing is sent.
		model.start()
		await model.refresh()
		try await Task.sleep(for: .milliseconds(100))
		#expect(server.requests("GET /api/screen").count == 1)

		model.resume()
		try await Self.until("one request") { server.requests("GET /api/screen").count == 2 }
		try await Task.sleep(for: .milliseconds(300))
		#expect(!model.halted, "resume recovered: \(model.status)")
		#expect(server.requests("GET /api/screen").count == 2, "one tap, one request")
		model.stop()
	}

	@Test func onlyResumeClearsTheRefusal() async throws {
		let backend = FakeTerminalBackend(screenError: .unauthorized("no"))
		let m = Self.model(backend)
		m.start()
		try await TerminalModelTests.settle()
		m.start()
		#expect(await backend.refusalsCleared == 0)
		await backend.setScreenError(nil)
		m.resume()
		try await TerminalModelTests.settle()
		#expect(await backend.refusalsCleared == 1)
		#expect(m.status == .live)
		m.stop()
	}

	// MARK: Keys

	/// Down is slow to land; Return, tapped after it, must still arrive after it. As
	/// independent requests Return overtook Down and chose the wrong option.
	@Test func keysLandInTheOrderTheyWerePressed() async throws {
		let backend = FakeTerminalBackend()
		await backend.setKeyDelay(.milliseconds(200), for: .down)
		let m = Self.model(backend)
		let a = m.press(.down)
		let b = m.press(.up)
		let c = m.press(.enter)
		await a.value
		await b.value
		await c.value
		#expect(await backend.keys == [.down, .up, .enter])
	}

	@Test func aKeyAfterARefusalIsNotSent() async throws {
		let backend = FakeTerminalBackend(screenError: .unauthorized("no"))
		let m = Self.model(backend)
		m.start()
		try await TerminalModelTests.settle()
		#expect(m.halted)
		await m.press(.down).value
		#expect(await backend.keys.isEmpty)
	}

	/// Up is tapped while Down is still in the air, so nothing is halted when Up is
	/// pressed and only the queue's own check can stop it. Down comes back refused:
	/// Up must not send the refused password again.
	@Test func aRefusedKeyDropsTheOnesQueuedBehindIt() async throws {
		let backend = FakeTerminalBackend()
		await backend.setKeyDelay(.milliseconds(200), for: .down)
		await backend.setKeyError(.unauthorized("no"), for: .down)
		let m = Self.model(backend)
		let down = m.press(.down)
		let up = m.press(.up)
		await down.value
		await up.value
		#expect(m.halted)
		#expect(await backend.keyCalls == 1, "Up went out behind a refusal")
	}

	/// Esc is slow to land; a message sent after tapping it must land after it, or the
	/// Esc meant for the screen as it was lands on the message.
	@Test func aSendWaitsForKeysTappedBeforeIt() async throws {
		let backend = FakeTerminalBackend()
		await backend.setKeyDelay(.milliseconds(200), for: .escape)
		let m = Self.model(backend)
		let esc = m.press(.escape)
		m.draft = "hello"
		await m.send()
		await esc.value
		#expect(await backend.landed == ["key:escape", "send"])
	}

	/// A delivered message put back into the box while it was in the air (the keyboard
	/// re-committing a pending suggestion) is cleared once the send is confirmed; text
	/// typed since is not touched.
	@Test func aDeliveredMessageHandedBackToTheBoxIsCleared() async throws {
		let backend = FakeTerminalBackend()
		await backend.setSendDelay(.milliseconds(300))
		let m = Self.model(backend)
		m.draft = "the iOS app"
		let sending = Task { await m.send() }
		try await Self.until("sending") { await backend.sends.count == 1 }
		m.draft = "the iOS app"
		await sending.value
		#expect(m.draft.isEmpty)

		m.draft = "second"
		let again = Task { await m.send() }
		try await Self.until("sending") { await backend.sends.count == 2 }
		m.draft = "typed meanwhile"
		await again.value
		#expect(m.draft == "typed meanwhile")
	}

	/// Send Now's trailing ⌃⏎ goes through the queue, so a key tapped while the
	/// message was in the air is not overtaken by it.
	@Test func theTrailingInterruptWaitsForKeysQueuedDuringTheSend() async throws {
		let backend = FakeTerminalBackend()
		await backend.setSendDelay(.milliseconds(500))
		await backend.setKeyDelay(.milliseconds(800), for: .escape)
		let m = Self.model(backend)
		m.draft = "hello"
		let sending = Task { await m.send(thenInterrupt: true) }
		try await Self.until("sending") { await backend.sends.count == 1 }
		let esc = m.press(.escape)
		await sending.value
		await esc.value
		#expect(await backend.landed == ["send", "key:escape", "key:ctrl+enter"])
	}

	/// A read asked for while one is in the air, then a plain stop() with no restart:
	/// nobody is looking, so the asked-for read is dropped rather than sent.
	@Test func aReadAskedForMidReadIsDroppedByAPlainStop() async throws {
		let backend = FakeTerminalBackend()
		await backend.setScreenDelay(.milliseconds(300))
		let m = Self.model(backend)
		m.start()
		try await Self.until("read started") { await backend.screenCalls == 1 }
		await m.refresh()
		m.stop()
		try await Task.sleep(for: .milliseconds(600))
		#expect(await backend.screenCalls == 1)
	}

	// MARK: Stopping

	/// stop() while a read is in the air cancels it; the cancellation is not the server
	/// failing and must not show as trouble.
	@Test func stoppingMidReadIsNotTrouble() async throws {
		let backend = FakeTerminalBackend()
		await backend.setScreenDelay(.milliseconds(300))
		let m = Self.model(backend)
		m.start()
		try await Self.until("read started") { await backend.screenCalls == 1 }
		m.stop()
		try await Task.sleep(for: .milliseconds(100))
		#expect(m.status == .loading)
		m.start()
		try await Task.sleep(for: .milliseconds(100))
		#expect(m.status == .loading)
		await backend.setScreenDelay(nil)
		try await Self.until("live") { m.status == .live }
		m.stop()
	}

	/// The screen went away (its model is released): a picture still uploading is
	/// abandoned instead of running on for up to 150 s.
	@Test func leavingTheScreenCancelsUploads() async throws {
		let backend = FakeTerminalBackend()
		await backend.setUploadDelay(.seconds(30))
		var m: TerminalModel? = Self.model(backend)
		let composer = try #require(m?.composer)
		composer.attach { ComposerModelTests.png }
		try await Self.until("uploading") { await backend.uploads.count == 1 }
		m = nil
		try await Self.until("canceled") { await backend.uploadsCanceled == 1 }
		_ = m
	}
}
