import Foundation
import Testing

@testable import Guildhall

struct DeepLinkTests {
	private func route(_ text: String) -> Route? {
		guard let url = URL(string: text) else { return nil }
		return DeepLink.parse(url)
	}

	@Test func uuidSession() {
		let id = "3f2504e0-4f89-11d3-9a0c-0305e82c3301"
		#expect(route("guildhall://session/\(id)") == .session(SessionID(id)!))
	}

	@Test func uppercaseUUIDIsAccepted() {
		#expect(route("guildhall://session/3F2504E0-4F89-11D3-9A0C-0305E82C3301") != nil)
	}

	@Test func startingSession() {
		#expect(route("guildhall://session/starting-4242") == .session(SessionID("starting-4242")!))
	}

	@Test(arguments: [
		"guildhall://session/",
		"guildhall://session",
		"guildhall://session/not-a-uuid",
		"guildhall://session/3f2504e0-4f89-11d3-9a0c-0305e82c330",  // one short
		"guildhall://session/3f2504e04f8911d39a0c0305e82c3301",  // no dashes
		"guildhall://session/starting-",
		"guildhall://session/starting-abc",
		"guildhall://session/starting--1",
		"guildhall://session/starting-0",
		"guildhall://session/starting-012",
		"guildhall://session/starting-12345678901",
		"guildhall://session/starting%2D12",  // decodes to a valid id; must not be decoded
		"guildhall://session/..%2F..%2Fapi",
		"guildhall://session/starting-12/extra",
		"guildhall://session/starting-12?x=1",
		"guildhall://session/starting-12#top",
		"guildhall://sessions/starting-12",
		"guildhall://user@session/starting-12",
		"https://session/starting-12",
		"guildhall:session/starting-12",
	])
	func malformedLinksAreRefused(_ text: String) {
		#expect(route(text) == nil)
	}

	/// The control-request notification's `click` (API.md §9.1).
	@Test(arguments: ["guildhall://grants", "guildhall://grants/", "GUILDHALL://Grants"])
	func grantsLink(_ text: String) {
		#expect(route(text) == .grants)
	}

	@Test(arguments: [
		"guildhall://grants/4821",
		"guildhall://grants?id=abc",
		"guildhall://grants#x",
		"guildhall://grants:80",
		"guildhall://user@grants",
		"guildhall://grant",
		"guildhall:grants",
		"https://grants",
	])
	func malformedGrantsLinksAreRefused(_ text: String) {
		#expect(route(text) == nil)
	}

	@MainActor @Test func routerOpensGrants() {
		let router = AppRouter()
		router.show(.session(SessionID("starting-9")!))
		#expect(router.open(DeepLink.grants))
		#expect(router.path == [.grants])
	}

	@Test func roundTrip() {
		let id = SessionID("starting-7")!
		#expect(DeepLink.parse(DeepLink.url(for: id)) == .session(id))
	}

	@MainActor @Test func routerReplacesTheStack() {
		let router = AppRouter()
		router.show(.settings)
		#expect(router.open(URL(string: "guildhall://session/starting-9")!))
		#expect(router.path == [.session(SessionID("starting-9")!)])
		#expect(router.rejectedLink == nil)
	}

	@MainActor @Test func routerKeepsTheStackOnABadLink() {
		let router = AppRouter()
		router.show(.settings)
		let bad = URL(string: "guildhall://session/nope")!
		#expect(!router.open(bad))
		#expect(router.path == [.settings])
		#expect(router.rejectedLink == bad)
	}
}
