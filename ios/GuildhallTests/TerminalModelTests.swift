import Foundation
import Testing

@testable import Guildhall

/// Polling, keys and sending (`TerminalModel`), against `FakeTerminalBackend`.
@MainActor
struct TerminalModelTests {
	/// Every wait the model asks for, returned at once so a test runs in milliseconds.
	final class Waits: @unchecked Sendable {
		private let lock = NSLock()
		private var list: [Duration] = []
		var all: [Duration] { lock.withLock { list } }
		func record(_ d: Duration) { lock.withLock { list.append(d) } }
	}

	static func model(_ backend: FakeTerminalBackend, waits: Waits = Waits()) -> TerminalModel {
		TerminalModel(sessionID: FakeTerminalBackend.sessionID, backend: backend) { d in
			waits.record(d)
			try await Task.sleep(for: .milliseconds(1))
		}
	}

	/// Let the polling loop run for a while in real time.
	static func settle() async throws { try await Task.sleep(for: .milliseconds(300)) }

	// MARK: Polling

	@Test func aRefusedPasswordStopsPollingAfterOneRequest() async throws {
		// The browser once re-sent a rejected password every 2 s and locked the phone
		// out for 30 minutes at a time (API.md §0.3). One refusal ends it.
		let backend = FakeTerminalBackend(screenError: .unauthorized("wrong control password"))
		let m = Self.model(backend)
		m.start()
		try await Self.settle()
		#expect(await backend.screenCalls == 1)
		#expect(m.status == .stopped(.unauthorized("wrong control password")))
		// Nothing restarts it but the person: coming back to the foreground does not.
		m.start()
		await m.refresh()
		await m.press(.down).value
		try await Self.settle()
		#expect(await backend.screenCalls == 1)
		#expect(await backend.keys.isEmpty)
		m.stop()
	}

	@Test func controlOffStopsPollingToo() async throws {
		let backend = FakeTerminalBackend(screenError: .controlOff("Control is off on the Mac."))
		let m = Self.model(backend)
		m.start()
		try await Self.settle()
		#expect(await backend.screenCalls == 1)
		m.stop()
	}

	@Test func resumeIsTheOnlyWayBack() async throws {
		let backend = FakeTerminalBackend(screenError: .unauthorized("no"))
		let m = Self.model(backend)
		m.start()
		try await Self.settle()
		await backend.setScreenError(nil)
		m.resume()
		try await Self.settle()
		#expect(m.status == .live)
		#expect(m.grid != nil)
		m.stop()
	}

	@Test func transientFailuresKeepPollingAndBackOff() async throws {
		let backend = FakeTerminalBackend(screenError: .transient("could not reach guildhall"))
		let waits = Waits()
		let m = Self.model(backend, waits: waits)
		m.start()
		try await Self.settle()
		m.stop()
		#expect(await backend.screenCalls > 5)
		#expect(Array(waits.all.prefix(6)) == [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30)])
		if case .trouble = m.status {} else { Issue.record("expected trouble, got \(m.status)") }
	}

	@Test func pollsEveryTwoSecondsWhileHealthy() async throws {
		let backend = FakeTerminalBackend()
		let waits = Waits()
		let m = Self.model(backend, waits: waits)
		m.start()
		try await Self.settle()
		m.stop()
		#expect(waits.all.count > 2)
		// The fixture never changes after the first read, so after five 304s it slows.
		#expect(Array(waits.all.prefix(5)) == Array(repeating: .seconds(2), count: 5))
	}

	@Test func aStillScreenSlowsDownAndAChangeSpeedsItUp() async throws {
		let backend = FakeTerminalBackend()
		let waits = Waits()
		let m = Self.model(backend, waits: waits)
		m.start()
		try await Self.settle()
		#expect(Array(waits.all.prefix(7)) == [.seconds(2), .seconds(2), .seconds(2), .seconds(2), .seconds(2), .seconds(5), .seconds(5)])
		await backend.setScreen(FakeTerminalBackend.fixture + Data(" ".utf8))
		let before = waits.all.count
		try await Self.settle()
		m.stop()
		#expect(waits.all.dropFirst(before).prefix(3).contains(.seconds(2)), "a changed screen reads at 2 s again")
	}

	@Test func aKeyPressReadsQuicklyAgain() async throws {
		let backend = FakeTerminalBackend()
		let waits = Waits()
		let m = Self.model(backend, waits: waits)
		m.start()
		try await Self.settle()
		#expect(waits.all.last == .seconds(5))
		// Counted from before the press: the test's waits are 1 ms, so by the time the
		// press returns the loop has already slowed again after its quick reads.
		let before = waits.all.filter { $0 >= .seconds(2) }.count
		await m.press(.down).value
		try await Self.settle()
		m.stop()
		#expect(waits.all.filter { $0 >= .seconds(2) }.dropFirst(before).contains(.seconds(2)))
	}

	@Test func stopEndsPolling() async throws {
		let backend = FakeTerminalBackend()
		let m = Self.model(backend)
		m.start()
		try await Self.settle()
		m.stop()
		// A read already handed to the backend can still land after stop(): cancelling
		// does not un-send it. Counting from the instant of stop() failed intermittently.
		try await Task.sleep(for: .milliseconds(50))
		let before = await backend.screenCalls
		try await Self.settle()
		#expect(await backend.screenCalls == before)
	}

	@Test func sendsTheTagBackAndForgetsItAfterAnError() async throws {
		let backend = FakeTerminalBackend()
		let m = Self.model(backend)
		await m.refresh()
		let first = m.grid
		#expect(first != nil)
		await m.refresh()
		#expect(m.grid == first, "a 304 keeps the screen")
		await backend.setScreenError(.transient("x"))
		await m.refresh()
		await backend.setScreenError(nil)
		await m.refresh()
		#expect(await backend.tagsSent == [nil, "\"fixture-1\"", "\"fixture-1\"", nil])
		#expect(m.status == .live)
	}

	// MARK: Keys

	@Test func keysAreExactlyTheOnesTheServerAccepts() {
		// src/control.ts:348-384; anything else is a 400.
		#expect(TerminalKey.allCases.map(\.rawValue) == ["up", "down", "enter", "escape", "ctrl+enter", "shift+tab", "ctrl+b", "ctrl+o"])
		#expect(TerminalKey.allCases.map(\.label) == ["Up", "Down", "Return", "Esc", "Send Now", "Mode", "Background", "Transcript"])
		#expect(TerminalKey.allCases.compactMap(\.symbol) == ["chevron.up", "chevron.down", "return"])
	}

	@Test func aKeyIsPressedThenTheScreenIsRead() async throws {
		let backend = FakeTerminalBackend()
		let waits = Waits()
		let m = Self.model(backend, waits: waits)
		await m.press(.down).value
		#expect(await backend.keys == [.down])
		#expect(waits.all.first == .milliseconds(120), "waits for the program to redraw before looking")
		#expect(await backend.screenCalls == 1)
	}

	@Test func enterWithTextSendsTheText() async throws {
		let backend = FakeTerminalBackend()
		let m = Self.model(backend)
		m.draft = "yes please"
		await m.press(.enter).value
		#expect(await backend.keys.isEmpty)
		#expect(await backend.sends.map(\.text) == ["yes please"])
		m.draft = "now"
		await m.press(.ctrlEnter).value
		#expect(await backend.sends.map(\.text) == ["yes please", "now"])
		#expect(await backend.keys == [.ctrlEnter], "sent first, then interrupts")
	}

	// MARK: Sending

	@Test func aRetryReusesTheIdempotencyKey() async throws {
		let backend = FakeTerminalBackend(sendErrors: [.transient("The Mac did not answer in time.")])
		let m = Self.model(backend)
		m.draft = "run the tests"
		await m.send()
		#expect(m.sendFailed)
		#expect(m.draft == "run the tests", "the text comes back")
		#expect(m.note?.contains("sending again is safe") == true)
		await m.send()
		let sends = await backend.sends
		#expect(sends.count == 2)
		#expect(sends[0].key == sends[1].key, "a retry is the same message")
		#expect(sends[0].key.count == 32)
		#expect(!m.sendFailed)
		// A confirmed send ends that key; the next message gets its own.
		m.draft = "run the tests"
		await m.send()
		#expect(await backend.sends[2].key != sends[0].key)
	}

	@Test func anEditedMessageGetsANewKey() async throws {
		let backend = FakeTerminalBackend(sendErrors: [.transient("lost")])
		let m = Self.model(backend)
		m.draft = "first version"
		await m.send()
		m.draft = "second version"
		await m.send()
		let sends = await backend.sends
		#expect(sends[0].key != sends[1].key)
	}

	@Test func sendIsOneLineAndWithinTheLimit() async throws {
		let backend = FakeTerminalBackend(sendNote: "queued — behind a background job")
		let m = Self.model(backend)
		m.draft = "one\ntwo\r\nthree"
		await m.send()
		#expect(await backend.sends.map(\.text) == ["one two three"])
		#expect(m.note == "queued — behind a background job", "the server's note is shown")
		m.draft = String(repeating: "x", count: TerminalModel.maxCharacters + 1)
		await m.send()
		#expect(await backend.sends.count == 1)
		#expect(m.draft.count == TerminalModel.maxCharacters + 1, "kept, not sent")
	}

	@Test func aRefusedSendStopsEverything() async throws {
		let backend = FakeTerminalBackend(sendErrors: [.unauthorized("wrong control password")])
		let m = Self.model(backend)
		m.draft = "hello"
		await m.send()
		#expect(m.halted)
		#expect(m.draft == "hello")
		#expect(await backend.screenCalls == 0, "no read after a refused send")
	}

	@Test func clearingCanBeUndone() {
		let m = Self.model(FakeTerminalBackend())
		m.draft = "a long message"
		m.clearDraft()
		#expect(m.draft.isEmpty)
		#expect(m.canUndoClear)
		m.clearDraft()
		#expect(m.draft == "a long message")
	}

	@Test func deadlineTimesOut() async {
		await #expect(throws: TerminalError.transient("The Mac did not answer in time.")) {
			try await deadline(0.05) { try await Task.sleep(for: .seconds(5)) }
		}
	}

	@Test(arguments: [
		(401, #"{"error":"wrong control password"}"#, "application/json", true),
		(401, "<html>", "text/html; charset=utf-8", true),
		(429, #"{"error":"too many wrong tries, wait 15s"}"#, "application/json", true),
		(403, #"{"error":"control is off"}"#, "application/json", true),
		(404, #"{"error":"no such session"}"#, "application/json", false),
		(400, #"{"error":"send one line at a time"}"#, "application/json", false),
		(503, #"{"error":"cmux is not running. start it"}"#, "application/json", false),
	] as [(Int, String, String, Bool)])
	func httpErrorsMapToWhatTheScreenDoes(_ c: (Int, String, String, Bool)) {
		let e = TerminalError.fromHTTP(status: c.0, body: Data(c.1.utf8), contentType: c.2)
		#expect(e.stopsPolling == c.3, "\(c.0) \(e)")
		if c.0 == 404 { #expect(e == .sessionGone("no such session")) }
		if c.0 == 400 { #expect(e == .refused("send one line at a time")) }
	}
}
