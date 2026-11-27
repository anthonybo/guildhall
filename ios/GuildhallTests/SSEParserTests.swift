import Foundation
import Testing

@testable import Guildhall

struct SSEParserTests {
	private func parse(_ chunks: [String]) -> [SSEEvent] {
		var parser = SSEParser()
		return chunks.flatMap { parser.feed(Array($0.utf8)) }
	}

	@Test func oneMessage() {
		#expect(parse(["data: {\"a\":1}\n\n"]) == [.message("{\"a\":1}")])
	}

	@Test func multiLineDataIsJoinedWithNewlines() {
		#expect(parse(["data: one\ndata: two\ndata:three\n\n"]) == [.message("one\ntwo\nthree")])
	}

	@Test func pingIsACommentNotAMessage() {
		#expect(parse([": ping\n\n", "data: x\n\n"]) == [.comment("ping"), .message("x")])
	}

	@Test func nothingDispatchesBeforeTheBlankLine() {
		var parser = SSEParser()
		#expect(parser.feed(Array("data: x\n".utf8)).isEmpty)
		#expect(parser.feed(Array("\n".utf8)) == [.message("x")])
	}

	@Test func splitAnywhere() {
		let wire = "data: {\"proj\":\"café\"}\n\n: ping\n\ndata: second\n\n"
		let whole = parse([wire])
		let bytes = Array(wire.utf8)
		// Every split point, including inside the two-byte é and between \n and \n.
		for cut in 1..<bytes.count {
			var parser = SSEParser()
			let events = parser.feed(bytes[..<cut]) + parser.feed(bytes[cut...])
			#expect(events == whole, "split at \(cut)")
		}
		#expect(whole == [.message("{\"proj\":\"café\"}"), .comment("ping"), .message("second")])
	}

	@Test func byteAtATime() {
		var parser = SSEParser()
		let events = Array("data: a\r\n\r\ndata: b\r\rdata: c\n\n".utf8).compactMap { parser.feed($0) }
		#expect(events == [.message("a"), .message("b"), .message("c")])
	}

	@Test func crlfSplitAcrossReadsIsOneLineEnd() {
		#expect(parse(["data: a\r", "\n\r", "\n"]) == [.message("a")])
	}

	@Test func otherFieldsAreReadPast() {
		#expect(parse(["event: update\nid: 7\nretry: 1000\ndata: x\n\n"]) == [.message("x")])
	}

	@Test func emptyEventsAreNotMessages() {
		#expect(parse(["\n\n\n", "event: nothing\n\n"]).isEmpty)
	}

	@Test func dataWithNoSpaceAndEmptyData() {
		#expect(parse(["data:x\n\ndata\n\n"]) == [.message("x"), .message("")])
	}
}

/// The reader on top of the parser, fed through a stub server in pieces.
struct StreamReaderTests {
	private static func snapshot(_ ids: [String]) -> String {
		"{\"sessions\":[\(ids.map { "{\"id\":\"\($0)\"}" }.joined(separator: ","))],\"at\":1}"
	}

	@Test func deliversEachSnapshotAcrossPartialChunks() async throws {
		let server = StubServer()
		let wire = "data: \(Self.snapshot(["starting-1"]))\n\n: ping\n\ndata: \(Self.snapshot(["starting-1", "starting-2"]))\n\n"
		let bytes = Data(wire.utf8)
		// Cut into 7-byte reads so every message spans several.
		let chunks = stride(from: 0, to: bytes.count, by: 7).map { bytes[$0..<min($0 + 7, bytes.count)] }
		server.on("GET /api/stream", StubServer.Reply(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: chunks.map { Data($0) }))
		let (api, _) = server.api(sid: "TEST-ONLY-sid")

		let got = Collected()
		try await StreamReader.read(try await api.stream()) { await got.add($0.sessions.map(\.id)) }
		#expect(await got.all == [["starting-1"], ["starting-1", "starting-2"]])
		#expect(server.requests.first?.header("Authorization") == "Bearer TEST-ONLY-sid")
	}

	@Test func streamSignsInAgainOnExpiredSession() async throws {
		let server = StubServer()
		server.on("GET /api/stream", .html(401), StubServer.Reply(status: 200, chunks: [Data("data: \(Self.snapshot([]))\n\n".utf8)]))
		server.on("POST /auth", .signedIn("TEST-ONLY-new"))
		let (api, _) = server.api(sid: "TEST-ONLY-old")
		let got = Collected()
		try await StreamReader.read(try await api.stream()) { await got.add($0.sessions.map(\.id)) }
		#expect(await got.all == [[]])
		#expect(server.requests("POST /auth").count == 1)
	}
}

private actor Collected {
	var all: [[String]] = []
	func add(_ ids: [String]) { all.append(ids) }
}
