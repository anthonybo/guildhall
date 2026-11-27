import SwiftUI
import UIKit

/// The pictures of one open history, fetched once each and kept for as long as it is.
///
/// Fetched only when its row is built, which in a lazy stack is when it nears the
/// screen — the browser does the same (`web/historyimage.ts`), because one real session
/// measured 72 pictures and 24 MB, most of which nobody scrolls back to.
///
/// Bounded at 24, the number the browser keeps for the terminal's pictures
/// (`web/termimages.ts`): a phone that kept every one would be killed for memory long
/// before anyone scrolled back that far. Each is also shrunk to the longest side a
/// phone screen can show, for the same reason.
actor HistoryImages {
	static let limit = 24
	/// Three times a 430-point-wide phone: anything bigger is pixels nobody sees.
	static let maxSide: CGFloat = 1600

	private let api: TranscriptAPI
	private let sessionID: SessionID
	private var images: [String: UIImage] = [:]
	/// Least recently used first.
	private var order: [String] = []
	/// So two rows showing the same picture, or a row redrawn mid-fetch, ask once.
	private var inFlight: [String: Task<UIImage, Error>] = [:]

	init(api: TranscriptAPI, sessionID: SessionID) {
		self.api = api
		self.sessionID = sessionID
	}

	func image(_ ref: String) async throws -> UIImage {
		if let hit = images[ref] {
			touch(ref)
			return hit
		}
		if let pending = inFlight[ref] { return try await pending.value }
		let api = self.api
		let id = self.sessionID
		let task = Task<UIImage, Error> {
			let data = try await api.image(sessionID: id, ref: ref)
			guard let image = UIImage(data: data) else { throw APIError.badResponse("not a picture") }
			return await Self.shrunk(image)
		}
		inFlight[ref] = task
		defer { inFlight[ref] = nil }
		let image = try await task.value
		images[ref] = image
		touch(ref)
		while order.count > Self.limit { images[order.removeFirst()] = nil }
		return image
	}

	/// How many are held, for tests.
	var count: Int { images.count }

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
					.accessibilityLabel(caption ?? "Picture")
					.accessibilityHint("Opens it full screen.")
				} else if failed {
					Label("The picture could not be loaded.", systemImage: "photo.badge.exclamationmark")
						.font(.footnote)
						.foregroundStyle(.secondary)
				} else {
					RoundedRectangle(cornerRadius: 8)
						.fill(.quaternary)
						.frame(height: 160)
						.overlay { ProgressView() }
				}
			}
		}
		.task(id: ref) {
			do { image = try await images.image(ref) } catch { failed = true }
		}
		.fullScreenCover(isPresented: $zoomed) {
			if let image { ZoomedImage(image: image) }
		}
	}
}

private struct ZoomedImage: View {
	let image: UIImage
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			ScrollView([.horizontal, .vertical]) {
				Image(uiImage: image)
					.resizable()
					.scaledToFit()
					.containerRelativeFrame([.horizontal, .vertical])
			}
			.background(.black)
			.toolbar {
				ToolbarItem(placement: .topBarTrailing) {
					Button("Done") { dismiss() }
				}
			}
		}
	}
}
