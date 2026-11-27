import Foundation
import Testing

@testable import Guildhall

/// Checks the App Transport Security rules in project.yml, as iOS applies them.
///
/// The tests are hosted in the app, so they run under its Info.plist. ATS refuses
/// a disallowed plain-http request before any network traffic, with
/// NSURLErrorAppTransportSecurityRequiresSecureConnection; anything else (a DNS
/// failure, a refused connection, a timeout) means ATS let it through. So none of
/// these needs a server, and none of them contacts a real one: the allowed hosts
/// do not exist, and the refused ones are refused before leaving the device.
struct TransportSecurityTests {
	/// The URL error code the request ended with, or 0 if it succeeded.
	private func outcome(_ text: String) async -> Int {
		let config = URLSessionConfiguration.ephemeral
		config.timeoutIntervalForRequest = 3
		config.timeoutIntervalForResource = 3
		let session = URLSession(configuration: config)
		do {
			_ = try await session.data(from: URL(string: text)!)
			return 0
		} catch {
			return (error as NSError).code
		}
	}

	@Test(arguments: [
		"http://guildhall-ats-probe.no-such-tailnet.ts.net:4319/",  // MagicDNS full name: the ts.net exception
		"http://127.0.0.1:9/",  // a local IP address: NSAllowsLocalNetworking
		"http://guildhall-ats-probe:4319/",  // a MagicDNS short name
	])
	func tailnetHostsAreAllowed(_ url: String) async {
		let code = await outcome(url)
		#expect(code != NSURLErrorAppTransportSecurityRequiresSecureConnection, "\(url) ended with \(code)")
	}

	@Test(arguments: [
		"http://example.com/",
		"http://ts.net.example.com/",  // ends with a different domain: not covered
		"http://examplets.net/",
		// A Tailscale address. Not what we want, but what iOS does: local
		// networking does not include 100.64/10 (see project.yml). Kept here so
		// a change in that behavior is noticed and the advice can be updated.
		"http://100.64.0.1:9/",  // allow-personal: first address of the CGNAT range, not a real machine
	])
	func internetHostsStayRefused(_ url: String) async {
		let code = await outcome(url)
		#expect(code == NSURLErrorAppTransportSecurityRequiresSecureConnection, "\(url) ended with \(code)")
	}
}
