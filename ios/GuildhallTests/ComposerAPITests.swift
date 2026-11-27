import Foundation
import Testing

@testable import Guildhall

/// `ComposerAPI` against a stub server: what `/api/upload` and `/api/commands` put on
/// the wire, and when an upload is tried again.
struct ComposerAPITests {
	static let picture = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: UInt8(9), count: 40))

	@Test func uploadSendsTheRawBytesBehindTheControlGate() async throws {
		let server = StubServer()
		server.on("POST /api/upload", .json(200, #"{"ok":true,"path":"/Users/x/Library/Caches/guildhall/uploads/ab12.png"}"#))
		let (api, _) = server.api(sid: "SID")
		let path = try await ComposerAPI(api).upload(Self.picture)
		#expect(path == "/Users/x/Library/Caches/guildhall/uploads/ab12.png")
		let seen = try #require(server.requests("POST /api/upload").first)
		#expect(seen.body == Self.picture, "the bytes themselves: not JSON, not multipart")
		#expect(seen.header(APIClient.controlHeader) == "TEST-ONLY-control")
		#expect(seen.header("Authorization") == "Bearer SID")
		#expect(seen.timeout == ComposerAPI.uploadTimeout)
	}

	@Test(arguments: [400, 413, 404])
	func aRefusalIsNeverRetried(_ status: Int) async throws {
		let server = StubServer()
		server.on("POST /api/upload", .json(status, #"{"error":"that is not a PNG, JPEG, GIF or WebP image"}"#))
		let (api, _) = server.api(sid: "SID")
		await #expect(throws: APIError.server(status: status, message: "that is not a PNG, JPEG, GIF or WebP image")) {
			try await ComposerAPI(api).upload(Self.picture)
		}
		#expect(server.requests("POST /api/upload").count == 1)
	}

	@Test func aTimeoutIsTriedOnceMore() async throws {
		let server = StubServer()
		server.on("POST /api/upload", .failure(.timedOut), .json(200, #"{"ok":true,"path":"/tmp/u/1.png"}"#))
		let (api, _) = server.api(sid: "SID")
		#expect(try await ComposerAPI(api).upload(Self.picture) == "/tmp/u/1.png")
		let both = server.requests("POST /api/upload")
		#expect(both.count == 2)
		#expect(both.allSatisfy { $0.body == Self.picture })
	}

	@Test func onlyOnce() async throws {
		let server = StubServer()
		server.on("POST /api/upload", .failure(.timedOut))
		let (api, _) = server.api(sid: "SID")
		await #expect(throws: APIError.timedOut) { try await ComposerAPI(api).upload(Self.picture) }
		#expect(server.requests("POST /api/upload").count == 2)
	}

	@Test func aDroppedConnectionIsNotRetried() async throws {
		// Not a timeout: the request may or may not have arrived, and the person sees why.
		let server = StubServer()
		server.on("POST /api/upload", .failure(.networkConnectionLost))
		let (api, _) = server.api(sid: "SID")
		await #expect(throws: (any Error).self) { try await ComposerAPI(api).upload(Self.picture) }
		#expect(server.requests("POST /api/upload").count == 1)
	}

	@Test func aRefusedPasswordIsLatchedAndNeverSentAgain() async throws {
		let server = StubServer()
		server.on("POST /api/upload", .json(401, #"{"error":"wrong control password"}"#))
		let (api, _) = server.api(sid: "SID")
		let composer = ComposerAPI(api)
		await #expect(throws: APIError.control(.wrongPassword)) { try await composer.upload(Self.picture) }
		await #expect(throws: APIError.control(.wrongPassword)) { try await composer.upload(Self.picture) }
		await #expect(throws: APIError.control(.wrongPassword)) { _ = try await composer.commands(sessionID: nil) }
		#expect(server.requests.filter { $0.path != "/auth" }.count == 1, "one wrong try, not three")
	}

	@Test func overTheLimitIsRefusedWithoutSending() async throws {
		let server = StubServer()
		let (api, _) = server.api(sid: "SID")
		await #expect(throws: APIError.self) {
			try await ComposerAPI(api).upload(Data(count: ComposerAPI.maxUploadBytes + 1))
		}
		#expect(server.requests.isEmpty)
	}

	// MARK: Commands

	@Test func commandsAskForTheSessionsProjectAndDecode() async throws {
		let server = StubServer()
		server.on("GET /api/commands", .json(200, #"""
		{"commands":[
		{"name":"clear","description":"Clear the conversation","scope":"built-in"},
		{"name":"example-review","description":"Review the diff","scope":"project"},
		{"name":"no-hint","scope":"user"},
		{"description":"nameless, dropped"},
		{"name":"future","description":"from a newer server","scope":"workspace"}]}
		"""#))
		let (api, _) = server.api(sid: "SID")
		let id = try #require(SessionID("starting-42"))
		let list = try await ComposerAPI(api).commands(sessionID: id)
		#expect(list.map(\.name) == ["clear", "example-review", "no-hint", "future"])
		#expect(list[1].scope == "project" && list[1].description == "Review the diff")
		#expect(list[2].description == "")
		#expect(list[3].scope == "workspace")
		let seen = try #require(server.requests("GET /api/commands").first)
		#expect(seen.query == "id=starting-42")
		#expect(seen.header(APIClient.controlHeader) == "TEST-ONLY-control")
	}

	@Test func aReplyWithoutTheListIsAnEmptyList() throws {
		#expect(try ComposerAPI.decodeCommands(Data("{}".utf8)).isEmpty)
		#expect(throws: APIError.self) { try ComposerAPI.decodeCommands(Data("<html>".utf8)) }
	}
}
