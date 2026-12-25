import SwiftUI
import UIKit

/// One of Claude Code's own thumbnails, fetched by its id. Tapping it opens it full screen.
///
/// The server places it by the messages around it (`src/data/thumbs.ts`), so it can fail
/// for a moment (the record is written just after the screen is drawn) or for good
/// (nothing around it to go by). It is asked for a few times, further apart each time,
/// and keeps its label meanwhile.
struct TerminalThumb: View {
	let ref: String
	let images: HistoryImages?

	@State private var image: UIImage?
	@State private var zoomed = false

	static let tallest: CGFloat = 220
	static let waits: [Duration] = [.zero, .seconds(2), .seconds(5), .seconds(15), .seconds(40)]

	var body: some View {
		Group {
			if let image {
				Button { zoomed = true } label: {
					Image(uiImage: image)
						.resizable()
						.scaledToFit()
						// Held to a height by its width: `maxHeight` took all 220 points for a
						// wide picture too, and left the rest of them blank under it.
						.frame(maxWidth: Self.tallest * image.size.width / max(1, image.size.height))
						.clipShape(RoundedRectangle(cornerRadius: 6))
				}
				.buttonStyle(.plain)
				.accessibilityLabel("Picture")
				.accessibilityHint("Opens it full screen.")
			} else {
				Label("picture", systemImage: "photo")
					.font(.caption.italic())
					.lineLimit(1)
					.foregroundStyle(.secondary)
					.padding(6)
					.overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.6)))
			}
		}
		.task(id: ref) {
			guard let images else { return }
			for wait in Self.waits {
				guard (try? await Task.sleep(for: wait)) != nil else { return }
				if let got = try? await images.image(ref) {
					image = got
					return
				}
			}
		}
		.fullScreenCover(isPresented: $zoomed) {
			if let image { ZoomedImage(image: image) }
		}
	}
}
