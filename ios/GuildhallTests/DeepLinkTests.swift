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
		#expect(route(text) == .allGrants)
	}

	@Test(arguments: [
		"guildhall://grants/4821",
		"guildhall://grants?id=abc",
		"guildhall://session/starting-12?computer=pc&x=1",
		"guildhall://session/starting-12?computer=pc%3A1",
		"guildhall://session/starting-12?computer=http://pc",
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

	/// A session notification from another computer names it, so the app opens it there.
	@Test func sessionLinkNamesItsComputer() {
		let url = URL(string: "guildhall://session/starting-12?computer=Desktop-A1B2C3D:4319")!
		#expect(DeepLink.parse(url) == .session(SessionID("starting-12")!))
		#expect(DeepLink.sessionComputer(url) == HostPort(host: "desktop-a1b2c3d", port: 4319))
		#expect(DeepLink.sessionComputer(URL(string: "guildhall://session/starting-12")!) == nil)
		#expect(DeepLink.sessionComputer(URL(string: "guildhall://grants?computer=pc:4319")!) == nil)
	}

	@Test(arguments: [
		("guildhall://grants?computer=desktop-a1b2c3d:4319", "desktop-a1b2c3d", 4319),
		("guildhall://grants?computer=Desktop-A1B2C3D", "desktop-a1b2c3d", 4319),  // port defaults, host lowercased
		("guildhall://grants/?computer=127.0.0.1:50123", "127.0.0.1", 50123),
		("guildhall://grants?computer=mymac.tail1234.ts.net:443", "mymac.tail1234.ts.net", 443),
	])
	func grantsLinkForAComputer(_ text: String, _ host: String, _ port: Int) {
		#expect(route(text) == .grants(HostPort(host: host, port: port)))
	}

	@Test(arguments: [
		"guildhall://grants?",
		"guildhall://grants?computer=",
		"guildhall://grants?computer=pc:",
		"guildhall://grants?computer=pc:0",
		"guildhall://grants?computer=pc:04319",
		"guildhall://grants?computer=pc:65536",
		"guildhall://grants?computer=pc:4319:1",
		"guildhall://grants?computer=pc%3A4319",  // escapes are refused, not decoded
		"guildhall://grants?computer=p%63",
		"guildhall://grants?computer=pc&computer=mac",
		"guildhall://grants?computer=pc&code=4821",  // a link never carries a code
		"guildhall://grants?code=4821",
		"guildhall://grants?Computer=pc",
		"guildhall://grants?computer=user@pc",
		"guildhall://grants?computer=http://pc",
		"guildhall://grants?computer=pc/api",
		"guildhall://grants?computer=-pc",
		"guildhall://grants?computer=pc_1",
		"guildhall://grants?computer=256.1.1.1",
		"guildhall://grants?computer=01.2.3.4",
		"guildhall://grants?computer=1234",
		"guildhall://grants?computer=pc#x",
		"guildhall://grants/x?computer=pc",
	])
	func malformedComputerLinksAreRefused(_ text: String) {
		#expect(route(text) == nil)
	}

	@Test func computerLinkRoundTrip() {
		let pc = HostPort(host: "desktop-a1b2c3d", port: 4319)!
		#expect(DeepLink.parse(DeepLink.grants(for: pc)) == .grants(pc))
	}

	/// Which saved computer a link means: host case-insensitive, port defaulted, and a
	/// bare name for a full one only when exactly one fits.
	@Test func linkMatchesSavedComputers() throws {
		let mac = Computer(name: "Mac", address: "mymac.tail1234.ts.net")
		let pc = Computer(name: "PC", address: "http://DESKTOP-A1B2C3D.tail1234.ts.net:4319/")
		let local = Computer(name: "Here", address: "127.0.0.1:50123")
		let tls = Computer(name: "TLS", address: "https://secure.tail1234.ts.net")
		let saved = [mac, pc, local, tls]
		func match(_ link: String) -> Computer? { HostPort(link: link)?.match(in: saved) }
		#expect(match("desktop-a1b2c3d.tail1234.ts.net:4319")?.id == pc.id)
		#expect(match("desktop-a1b2c3d.tail1234.ts.net")?.id == pc.id)
		#expect(match("desktop-a1b2c3d")?.id == pc.id, "the bare name of a saved full one")
		#expect(match("127.0.0.1:50123")?.id == local.id)
		#expect(match("secure.tail1234.ts.net:443")?.id == tls.id)
		// Behind `tailscale serve` the phone saves https (443) while the server names its own
		// port: the same machine, not a computer to add again.
		#expect(match("secure.tail1234.ts.net:4319")?.id == tls.id)
		#expect(match("secure:4319")?.id == tls.id)
		#expect(match("127.0.0.1") == nil, "another port is another server")
		#expect(match("desktop-a1b2c3d:4320") == nil)
		#expect(match("desktop-a1b2c3d.other.ts.net") == nil, "two qualified names are two machines")
		#expect(match("nowhere") == nil)
		#expect(match("127") == nil)
		// Ambiguous bare name: refused rather than guessed.
		let twin = Computer(name: "Twin", address: "desktop-a1b2c3d.elsewhere.ts.net")
		#expect(HostPort(link: "desktop-a1b2c3d")?.match(in: saved + [twin]) == nil)
	}

	/// A link to a computer the phone does not know only says so (never offers to add it), and one it knows
	/// without codes offers its form; neither shows a section, so no code from anywhere.
	@MainActor @Test func boardForUnknownAndIncompleteComputers() {
		let mac = Computer(name: "Mac", address: "mymac.tail1234.ts.net")
		let pc = Computer(name: "PC", address: "desktop-a1b2c3d:4319")
		let unknown = GrantsBoard(sections: [], saved: [mac, pc], focus: HostPort(link: "laptop:4319"))
		#expect(unknown.unknownFocus == HostPort(link: "laptop:4319"))
		#expect(unknown.incompleteFocus == nil)
		#expect(unknown.shown.isEmpty)
		let incomplete = GrantsBoard(sections: [], saved: [mac, pc], focus: HostPort(link: "DESKTOP-A1B2C3D"))
		#expect(incomplete.incompleteFocus?.id == pc.id)
		#expect(incomplete.unknownFocus == nil)
	}

	@MainActor @Test func routerOpensGrants() {
		let router = AppRouter()
		router.show(.session(SessionID("starting-9")!))
		#expect(router.open(DeepLink.grants))
		#expect(router.path == [.allGrants])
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
