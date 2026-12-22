import SwiftUI
import UIKit

/// A picture that pinches, pans and double-taps to zoom, as Photos does.
///
/// UIKit's scroll view rather than SwiftUI gestures: a SwiftUI `ScrollView` has no zoom at
/// all (the full-screen view could not be pinched, B-24), and a hand-built
/// MagnifyGesture + offset has to reinvent the bounce, the focal point and the pan limits
/// that `UIScrollView` gets right for free.
struct ZoomableImage: UIViewRepresentable {
	let image: UIImage
	/// How far past "fits the screen" a pinch can go. The picture is held at most
	/// 1600 px on a side (HistoryImages.maxSide), so past ~5x it is only bigger pixels.
	static let maxZoom: CGFloat = 5

	func makeUIView(context: Context) -> ZoomScrollView {
		let view = ZoomScrollView(image: image)
		view.maximumZoomScale = Self.maxZoom
		return view
	}

	func updateUIView(_ view: ZoomScrollView, context: Context) {}
}

/// A sharp picture of `part` (0...1) of a larger one.
struct ScreenDetail: Equatable {
	let image: UIImage
	let part: CGRect
}

/// A zoomable picture that is replaced as new ones arrive (the desktop view), without
/// throwing away the zoom: `ZoomableImage` builds its view once and never updates it.
struct LiveZoomableImage: UIViewRepresentable {
	let image: UIImage
	var detail: ScreenDetail?
	/// Called when a zoom or a move settles: the part in sight (nil when all of it is) and
	/// how many points wide it is drawn.
	var onLook: (CGRect?, CGFloat) -> Void = { _, _ in }
	/// Further than a still picture's: the detail is fetched, so on three monitors side by
	/// side in portrait even 10x is still real pixels.
	static let maxZoom: CGFloat = 10

	func makeUIView(context: Context) -> ZoomScrollView {
		let view = ZoomScrollView(image: image)
		view.maximumZoomScale = Self.maxZoom
		view.accessibilityIdentifier = "desktop-picture"
		view.onLook = onLook
		view.show(detail)
		return view
	}

	func updateUIView(_ view: ZoomScrollView, context: Context) {
		view.onLook = onLook
		view.show(image)
		view.show(detail)
	}
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
	private let imageView: UIImageView
	private let detailView = UIImageView()
	private var detail: ScreenDetail?
	var onLook: ((CGRect?, CGFloat) -> Void)?

	init(image: UIImage) {
		imageView = UIImageView(image: image)
		super.init(frame: .zero)
		imageView.contentMode = .scaleAspectFit
		addSubview(imageView)
		detailView.isHidden = true
		imageView.addSubview(detailView)
		delegate = self
		minimumZoomScale = 1
		showsVerticalScrollIndicator = false
		showsHorizontalScrollIndicator = false
		contentInsetAdjustmentBehavior = .never
		backgroundColor = .black
		let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
		doubleTap.numberOfTapsRequired = 2
		addGestureRecognizer(doubleTap)
		isAccessibilityElement = true
		accessibilityTraits = .image
		accessibilityHint = "Pinch or double-tap to zoom."
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("not from a storyboard") }

	private var laidOutFor: CGSize = .zero

	/// At zoom 1 the image view is the picture fitted to the screen; zoom scales that.
	/// Re-fitted only when the size changes (rotation), not on every scroll.
	override func layoutSubviews() {
		super.layoutSubviews()
		guard bounds.size != laidOutFor, bounds.width > 0, let size = imageView.image?.size, size.width > 0 else {
			center()
			return
		}
		laidOutFor = bounds.size
		zoomScale = 1
		let fit = min(bounds.width / size.width, bounds.height / size.height)
		imageView.frame = CGRect(x: 0, y: 0, width: size.width * fit, height: size.height * fit)
		contentSize = imageView.frame.size
		center()
		placeDetail()
		settled()
	}

	/// Keeps a picture smaller than the screen in the middle rather than the top left.
	private func center() {
		let dx = max(0, (bounds.width - contentSize.width) / 2)
		let dy = max(0, (bounds.height - contentSize.height) / 2)
		contentInset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
	}

	/// A new picture of the same scene (the desktop view's next frame): swapped in place,
	/// keeping the zoom and position the person chose. A different shape is re-fitted; a
	/// different size of the same shape is not, or the sharper picture that follows
	/// opening full screen would undo a zoom already made.
	func show(_ image: UIImage) {
		let old = imageView.image?.size ?? .zero
		let reshaped = abs(old.width * image.size.height - image.size.width * old.height) > 0.01 * old.width * image.size.height
		imageView.image = image
		if reshaped {
			laidOutFor = .zero
			setNeedsLayout()
		}
	}

	/// Lays the sharp part over the picture, where it belongs; it zooms and pans with it.
	func show(_ detail: ScreenDetail?) {
		guard detail != self.detail else { return }
		self.detail = detail
		detailView.image = detail?.image
		detailView.isHidden = detail == nil
		placeDetail()
	}

	private func placeDetail() {
		guard let part = detail?.part else { return }
		let size = imageView.bounds.size
		detailView.frame = CGRect(x: part.minX * size.width, y: part.minY * size.height, width: part.width * size.width, height: part.height * size.height)
	}

	/// The part of the picture in sight, 0...1, with a little around it so a small move
	/// needs no new picture; nil when not zoomed in.
	nonisolated static func part(offset: CGPoint, bounds: CGSize, content: CGSize, zoom: CGFloat) -> CGRect? {
		guard zoom > 1.05, content.width > 0, content.height > 0 else { return nil }
		let seen = CGRect(origin: offset, size: bounds).insetBy(dx: -bounds.width * 0.1, dy: -bounds.height * 0.1)
		let all = seen.intersection(CGRect(origin: .zero, size: content))
		guard !all.isNull, all.width > 0, all.height > 0 else { return nil }
		return CGRect(x: all.minX / content.width, y: all.minY / content.height, width: all.width / content.width, height: all.height / content.height)
	}

	private func settled() {
		guard let onLook else { return }
		let part = Self.part(offset: contentOffset, bounds: bounds.size, content: contentSize, zoom: zoomScale)
		// Not during a SwiftUI update, which is when a layout can land here.
		let points = (part?.width ?? 1) * contentSize.width
		Task { onLook(part, points) }
	}

	func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { settled() }
	func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settled() }
	func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		if !decelerate { settled() }
	}

	func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

	func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

	/// Double-tap zooms to 2.5x on the spot tapped, or back out when already in.
	@objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
		if zoomScale > minimumZoomScale {
			setZoomScale(minimumZoomScale, animated: true)
			return
		}
		let point = tap.location(in: imageView)
		let scale: CGFloat = 2.5
		let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
		zoom(to: CGRect(origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), size: size), animated: true)
	}
}
