import SwiftUI
import UIKit

/// The pictures of one open history, fetched once each and kept for as long as it is.
///
/// Fetched only when its row is built, which in a lazy stack is when it nears the
/// screen — the browser does the same (`web/historyimage.ts`), because one real session
/// measured 72 pictures and 24 MB, most of which nobody scrolls back to.
///
/// Bounded by what the decoded pictures cost, not only by how many there are: a phone
/// that kept every one would be killed for memory long before anyone scrolled back that
/// far. The count alone (24, the number the browser keeps for the terminal's pictures,
/// `web/termimages.ts`) was not a bound at all here: a 1600 px picture is 6-10 MB once
/// decoded, so 24 of them could hold 240 MB. 40 MB keeps at least four of the largest
/// and dozens of ordinary screenshots. Each is also shrunk to the longest side a phone
/// screen can show, for the same reason.
///
/// The cost is bounded rather than `maxSide` lowered: the row shows a picture 360 pt
/// tall, but a tap opens it full screen, where 1600 px is about what a 3x phone shows.
actor HistoryImages {
	static let limit = 24
	/// Bytes of decoded pixels kept, at most (see above).
	static let budget = 40 * 1024 * 1024
	/// Three times a 430-point-wide phone: anything bigger is pixels nobody sees.
	static let maxSide: CGFloat = 1600

	/// The bytes for a reference: a history entry's `<offset>:<n>`, or for the terminal's
	/// pictures the file name printed above one (`/api/image`).
	private let fetch: @Sendable (String) async throws -> Data
	private let budget: Int
	private var images: [String: UIImage] = [:]
	private var costs: [String: Int] = [:]
	/// The sum of `costs`.
	private var held = 0
	/// Least recently used first.
	private var order: [String] = []
	/// So two rows showing the same picture, or a row redrawn mid-fetch, ask once.
	private var inFlight: [String: Task<UIImage, Error>] = [:]

	init(api: TranscriptAPI, sessionID: SessionID, budget: Int = HistoryImages.budget) {
		self.init(budget: budget) { try await api.image(sessionID: sessionID, ref: $0) }
	}

	init(budget: Int = HistoryImages.budget, fetch: @escaping @Sendable (String) async throws -> Data) {
		self.fetch = fetch
		self.budget = budget
	}

	func image(_ ref: String) async throws -> UIImage {
		if let hit = images[ref] {
			touch(ref)
			return hit
		}
		if let pending = inFlight[ref] { return try await pending.value }
		let fetch = self.fetch
		let task = Task<UIImage, Error> {
			let data = try await fetch(ref)
			guard let image = UIImage(data: data) else { throw APIError.badResponse("not a picture") }
			return await Self.shrunk(image)
		}
		inFlight[ref] = task
		defer { inFlight[ref] = nil }
		let image = try await task.value
		if images[ref] == nil {
			let cost = Self.cost(image)
			images[ref] = image
			costs[ref] = cost
			held += cost
		}
		touch(ref)
		// The newest always stays, even alone over budget: it is the one on screen.
		while order.count > Self.limit || (held > budget && order.count > 1) {
			let old = order.removeFirst()
			images[old] = nil
			held -= costs.removeValue(forKey: old) ?? 0
		}
		return image
	}

	/// How many are held, and their decoded bytes, for tests.
	var count: Int { images.count }
	var bytes: Int { held }

	/// What a picture costs in memory once drawn: its decoded bitmap.
	static func cost(_ image: UIImage) -> Int {
		if let cg = image.cgImage { return cg.bytesPerRow * cg.height }
		return Int(image.size.width * image.scale * image.size.height * image.scale) * 4
	}

	private func touch(_ ref: String) {
		order.removeAll { $0 == ref }
		order.append(ref)
	}

	private static func shrunk(_ image: UIImage) async -> UIImage {
		let side = max(image.size.width, image.size.height)
		guard side > maxSide else { return image }
		let scale = maxSide / side
		let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
		return await image.byPreparingThumbnail(ofSize: size) ?? image
	}
}

/// One picture in the history: fetched through the control gate, then shown to fit
/// the width. Tapping it opens it full screen.
struct HistoryImageView: View {
	let ref: String
	let caption: String?
	let images: HistoryImages

	@State private var image: UIImage?
	@State private var failed = false
	@State private var zoomed = false
	/// Within a couple of screens of view: only then is it fetched and held, since the
	/// history builds every row it has (`HistoryView.list`).
	@State private var near = false
	/// How tall it was drawn, kept once it is let go so nothing on screen moves.
	@State private var height: CGFloat = 160

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			if let caption {
				Label(caption, systemImage: "photo")
					.font(.caption)
					.foregroundStyle(.secondary)
			}
			Group {
				if let image {
					Button { zoomed = true } label: {
						Image(uiImage: image)
							.resizable()
							.scaledToFit()
							.frame(maxHeight: 360, alignment: .leading)
							.clipShape(RoundedRectangle(cornerRadius: 8))
					}
					.buttonStyle(.plain)
					.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
					.accessibilityLabel(caption ?? "Picture")
					.accessibilityHint("Opens it full screen.")
				} else if failed {
					Label("The picture could not be loaded.", systemImage: "photo.badge.exclamationmark")
						.font(.footnote)
						.foregroundStyle(.secondary)
				} else {
					RoundedRectangle(cornerRadius: 8)
						.fill(.quaternary)
						.frame(height: height)
						.overlay { if near { ProgressView() } }
				}
			}
		}
		.onGeometryChange(for: Bool.self) { HistoryView.nearScreen($0, within: 1200) } action: { near = $0 }
		.task(id: near) {
			guard near else {
				if !zoomed { image = nil }
				return
			}
			guard image == nil else { return }
			do {
				image = try await images.image(ref)
				failed = false
			} catch {
				// Scrolled away while it was coming: asked again on the way back.
				if !Task.isCancelled { failed = true }
			}
		}
		.fullScreenCover(isPresented: $zoomed) {
			if let image { ZoomedImage(image: image) }
		}
	}
}

struct ZoomedImage: View {
	let image: UIImage
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			ZoomableImage(image: image)
				.ignoresSafeArea(edges: .bottom)
				.background(.black)
			.toolbar {
				ToolbarItem(placement: .topBarTrailing) {
					Button("Done") { dismiss() }
				}
			}
		}
	}
}
