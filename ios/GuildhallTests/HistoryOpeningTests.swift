import SwiftUI
import Testing
import UIKit

@testable import Guildhall

/// The history drawn in a window: opening it shows the conversation, never a blank
/// screen (B-47), and reading back keeps the reader's place.
///
/// Photographed rather than asked of the model: the model had every row and the scroll
/// view was in the right place while the screen was black.
@MainActor @Suite(.serialized) struct HistoryOpeningTests {
	/// The shape of a page that opened black every time and of one before it, and no word of them: T a tool call, I a
	/// picture it read, H a thought, A and U a reply and a message with the length of each
	/// line (# a heading, - a bullet). Made-up pages of about the same mix opened fine, so
	/// a fixture simpler than this checks nothing.
	static let shapes = [
		"H T T A118 T T T T T I T I T I I I I T I H T H T T A84 T H T A122 T T T A84 T A151 T T T I I H T T H T T I U107 H T T I U107 H T A84,0,301,0,11,-155,-98,-68,0,279,0,169,0,214,0,209,0,102,0,143 U38,168,151,0,17,612,18,8,65,-620,-408,-138,-273,0,30,-453,-326,-511,-203,-139,-334,-338,-201,-182,-69,-392,-44,0,92,-499,-277,-236,-435,-47,-197,0,24,-128,-74,-139,-98 U168 T T T I T T T",
		"A93 T A198 T A150 T A197,0,19,-180,-179,-104,0,419,0,165,0,26,118,66,0,95,0,168,0,197 U19,28,57,146,26,119,20 T H T A275,0,182,0,267,0,62,103,59,83,0,170 U19,28,57,146,26,133,20 T A244,0,-262,-126,-201,0,180,0,45,112,75,63,0,131,0,85,0,143,0,170 U4 A145 T A157 T T T T A134 U19,28,57,146,26,79,20 T A179 T T H T T T T A108 T T A167,0,-123,-213,-290,0,198,0,135,0,176 U33 T A175,0,102,-118,-99,0,103,0,107 U187 A363,0,101 T T H T U192 T I T",
	]

	static func conversation(_ shape: String, cursor: Int?) -> Data {
		var entries: [[String: Any]] = []
		for (i, mark) in shape.split(separator: " ").enumerated() {
			var entry: [String: Any] = ["at": "2026-12-25T15:\(String(format: "%02d", i % 60)):00.000Z", "role": "assistant", "text": ""]
			switch mark.first! {
			case "T":
				entry.merge(["kind": "tool", "text": "a.png", "tool": "Read", "id": "t\(i)"]) { $1 }
				entries.append(entry)
				entry = ["at": entry["at"]!, "role": "user", "kind": "result", "text": "done", "for": "t\(i)"]
			case "I": entry.merge(["kind": "image", "role": "user", "image": "\(i):0", "for": "t\(i - 1)"]) { $1 }
			case "H": entry.merge(["kind": "thinking", "text": "Weighing it up."]) { $1 }
			case let who:
				let lines = mark.dropFirst().split(separator: ",").map { line in
					let words = String(repeating: "words ", count: 200).prefix(Int(line.drop { !$0.isNumber })!)
					return line.first == "#" ? "## \(words)" : line.first == "-" ? "- \(words)" : String(words)
				}
				entry.merge(["kind": "text", "role": who == "U" ? "user" : "assistant", "text": lines.joined(separator: "\n")]) { $1 }
			}
			entries.append(entry)
		}
		return try! JSONSerialization.data(withJSONObject: ["entries": entries, "cursor": cursor as Any? ?? NSNull(), "end": 10])
	}

	static func picture(_ size: CGSize) -> Data {
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		return UIGraphicsImageRenderer(size: size, format: format).pngData { c in
			UIColor.orange.setFill()
			c.fill(CGRect(origin: .zero, size: size))
		}
	}

	static func server(_ shape: Int, older: Bool = false, pictures: TimeInterval = 0.05) -> StubServer {
		let server = StubServer()
		let newest = conversation(shapes[shape], cursor: older ? 500 : nil), before = conversation(shapes[(shape + 1) % 2], cursor: nil)
		let tall = picture(CGSize(width: 900, height: 1950)), wide = picture(CGSize(width: 1600, height: 300))
		server.respond = { request in
			let query = request.url?.query ?? ""
			if request.url!.path.contains("image") { return .init(status: 200, headers: ["Content-Type": "image/png"], chunks: [query.contains("5") ? wide : tall], delay: pictures) }
			if query.contains("after=") { return .json(200, #"{"entries":[],"end":10}"#) }
			return .init(status: 200, headers: ["Content-Type": "application/json"], chunks: [query.contains("before=") ? before : newest], delay: 0.02)
		}
		return server
	}

	@Observable final class Path { var shown: [Int] = [] }
	struct Opener: View {
		@Bindable var path: Path
		let api: GuildhallAPI
		var body: some View {
			NavigationStack(path: $path.shown) {
				Text("Session").navigationDestination(for: Int.self) { _ in
					HistoryView(sessionID: HistoryModelTests.id.rawValue, api: TranscriptAPI(api), title: "Example")
				}
			}
		}
	}

	/// Pushed onto a screen already up, as the app opens it.
	static func open(_ server: StubServer) async throws -> UIWindow {
		let (api, _) = server.api(sid: "TEST-ONLY-sid")
		let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
		let window = UIWindow(windowScene: scene)
		window.overrideUserInterfaceStyle = .dark
		let path = Path()
		window.rootViewController = UIHostingController(rootView: Opener(path: path, api: api))
		window.isHidden = false
		try await Task.sleep(for: .milliseconds(200))
		path.shown = [1]
		return window
	}

	/// Whether anything is drawn under the title bar.
	static func drawn(_ window: UIWindow) -> Bool {
		let size = CGSize(width: 100, height: 200)
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false) }
		guard let cg = image.cgImage else { return false }
		var pixels = [UInt8](repeating: 0, count: 100 * 200 * 4)
		let context = CGContext(data: &pixels, width: 100, height: 200, bitsPerComponent: 8, bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
		context?.draw(cg, in: CGRect(origin: .zero, size: size))
		let lit = (30..<190).reduce(0) { sum, y in sum + (0..<100).filter { pixels[(y * 100 + $0) * 4] > 40 }.count }
		return lit > 100
	}

	static func scroll(in view: UIView) -> UIScrollView? {
		if let found = view as? UIScrollView, found.bounds.height > 400 { return found }
		return view.subviews.lazy.compactMap { scroll(in: $0) }.first
	}

	@Test func openingShowsTheConversation() async throws {
		var blank: [Int] = []
		for (turn, wait) in [0.05, 0.4, 60].enumerated() {
			// Held here: let go of, the stub server is gone, and what is drawn is the error.
			let server = Self.server(0, older: true, pictures: wait)
			let window = try await Self.open(server)
			defer { window.isHidden = true }
			for _ in 0..<100 where Self.scroll(in: window) == nil { try await Task.sleep(for: .milliseconds(20)) }
			// Photographed all along, as looking at it does: it opened black less often without.
			for _ in 0..<12 {
				try await Task.sleep(for: .milliseconds(100))
				_ = Self.drawn(window)
			}
			#expect(Self.scroll(in: window) != nil, "no conversation was read")
			if !Self.drawn(window) { blank.append(turn) }
		}
		#expect(blank.isEmpty, "opened to a blank screen: openings \(blank) of 3")
	}

	@Test func readingBackKeepsThePlace() async throws {
		let server = Self.server(1, older: true)
		let window = try await Self.open(server)
		defer { window.isHidden = true }
		for _ in 0..<100 where Self.scroll(in: window) == nil { try await Task.sleep(for: .milliseconds(20)) }
		try await Task.sleep(for: .milliseconds(700))
		let view = try #require(Self.scroll(in: window))
		#expect(!server.requests.contains { $0.query?.contains("before=") == true }, "read back before anyone scrolled up")
		let height = view.contentSize.height
		#expect(view.contentOffset.y > height - view.bounds.height - 60, "did not open at the bottom")
		view.setContentOffset(CGPoint(x: 0, y: -view.adjustedContentInset.top), animated: false)
		var trace = ""
		for _ in 0..<12 { try await Task.sleep(for: .milliseconds(80)); trace += "\(Int(view.contentOffset.y))/\(Int(view.contentSize.height)) " }
		let added = view.contentSize.height - height
		#expect(added > 500, "the older page did not arrive")
		#expect(abs(view.contentOffset.y + view.adjustedContentInset.top - added) < 150, "the reader was moved: \(trace)")
	}
}
