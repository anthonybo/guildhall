import Foundation
import Testing

@testable import Guildhall

struct ServerAddressTests {
	@Test(arguments: [
		("mymac.example.ts.net", "http://mymac.example.ts.net:4319"),
		("  mymac.example.ts.net\n", "http://mymac.example.ts.net:4319"),
		("MyMac.Example.ts.net", "http://mymac.example.ts.net:4319"),
		("mymac:8080", "http://mymac:8080"),
		("http://mymac.example.ts.net:4319/", "http://mymac.example.ts.net:4319"),
		("http://100.64.0.1", "http://100.64.0.1:4319"),  // allow-personal: first CGNAT address, not a real machine
		("https://mymac.example.ts.net", "https://mymac.example.ts.net"),
		("HTTP://mymac", "http://mymac:4319"),
	])
	func accepted(_ typed: String, _ expected: String) throws {
		#expect(try ServerAddress.parse(typed).get().absoluteString == expected)
	}

	@Test(arguments: [
		("", ServerAddress.Problem.empty),
		("   ", .empty),
		("ftp://mymac", .unsupportedScheme),
		("http://", .missingHost),
		("http://mymac/api", .hasPath),
		("mymac/?x=1", .hasExtras),
		("mymac#top", .hasExtras),
		("http://me@mymac", .hasExtras),
	])
	func refused(_ typed: String, _ problem: ServerAddress.Problem) {
		#expect(throws: problem) { try ServerAddress.parse(typed).get() }
	}
}

struct APIClientTests {
	let client = APIClient(
		base: URL(string: "http://mymac.example.ts.net:4319")!,
		passcode: "TEST-ONLY-passcode", controlPassword: "TEST-ONLY-control")

	@Test func joinsPaths() {
		#expect(client.viewRequest("/api/sessions", sid: nil).url?.absoluteString == "http://mymac.example.ts.net:4319/api/sessions")
		#expect(client.viewRequest("api/sessions", sid: nil).url?.absoluteString == "http://mymac.example.ts.net:4319/api/sessions")
		#expect(client.viewRequest("/", sid: nil).url?.absoluteString == "http://mymac.example.ts.net:4319")
	}

	@Test func viewRequestsNeverCarryTheControlPassword() {
		let request = client.viewRequest("/api/sessions", sid: "TEST-ONLY-sid")
		#expect(request.value(forHTTPHeaderField: APIClient.controlHeader) == nil)
		#expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer TEST-ONLY-sid")
		let control = client.controlRequest("/api/screen", sid: "TEST-ONLY-sid")
		#expect(control.value(forHTTPHeaderField: APIClient.controlHeader) == "TEST-ONLY-control")
	}

	@Test func authBodyEscapesThePasscode() {
		let odd = APIClient(base: client.base, passcode: "1+2&3", controlPassword: "")
		#expect(odd.authRequest().httpBody == Data("code=1%2B2%263".utf8))
	}
}
