import SwiftUI

/// The desktop view as a picture-in-picture card floating over the whole app, so it
/// stays up while moving between the list and a session. Dragged, it settles in the
/// nearest corner as the system's video picture-in-picture does; pinched, it grows or
/// shrinks; tapped, it opens full screen, where the picture pinches and pans to read.
struct DesktopOverlay: View {
	@Environment(DesktopModel.self) private var model
	@Environment(ProcessesModel.self) private var processes
	@Environment(\.displayScale) private var scale
	@Environment(\.scenePhase) private var scenePhase
	@AppStorage("desktopCorner") private var chosen = Corner.bottomTrailing
	@AppStorage("desktopCardWidth") private var width: Double = 220
	@State private var drag: CGSize = .zero
	/// Where the card is: the corner it was put in, raised while the process sheet is up.
	private var corner: Corner { processes.showing ? chosen.raised : chosen }
	@State private var pinch: CGFloat = 1

	enum Corner: String {
		case topLeading, topTrailing, bottomLeading, bottomTrailing
		/// The same side, at the top: where a bottom card goes while a sheet covers the
		/// bottom half, so the game stays in sight while it is being ended.
		var raised: Corner {
			switch self {
			case .bottomLeading: .topLeading
			case .bottomTrailing: .topTrailing
			default: self
			}
		}
		var alignment: Alignment {
			switch self {
			case .topLeading: .topLeading
			case .topTrailing: .topTrailing
			case .bottomLeading: .bottomLeading
			case .bottomTrailing: .bottomTrailing
			}
		}
	}

	/// The card's width within the screen: never smaller than a thumbnail, never wider
	/// than the screen less its margins.
	nonisolated static func clamp(_ w: CGFloat, screen: CGFloat) -> CGFloat {
		min(max(w, 140), max(140, screen - 24))
	}

	/// Where a card let go at `center` settles: the nearest corner.
	nonisolated static func corner(for center: CGPoint, in size: CGSize) -> Corner {
		switch (center.x < size.width / 2, center.y < size.height / 2) {
		case (true, true): .topLeading
		case (false, true): .topTrailing
		case (true, false): .bottomLeading
		case (false, false): .bottomTrailing
		}
	}

	var body: some View {
		@Bindable var model = model
		GeometryReader { geo in
			if model.open && !model.expanded {
				let w = Self.clamp(width * pinch, screen: geo.size.width)
				card(width: w)
					.offset(drag)
					.gesture(DragGesture()
						.onChanged { drag = $0.translation }
						.onEnded { end in
							let start = origin(of: w, in: geo.size)
							let center = CGPoint(x: start.x + w / 2 + end.predictedEndTranslation.width,
							                     y: start.y + w * 0.3 + end.predictedEndTranslation.height)
							withAnimation(.spring(duration: 0.3)) {
								chosen = Self.corner(for: center, in: geo.size)
								drag = .zero
							}
						})
					.simultaneousGesture(MagnifyGesture()
						.onChanged { pinch = $0.magnification }
						.onEnded { _ in
							width = Self.clamp(width * pinch, screen: geo.size.width)
							pinch = 1
						})
					.padding(12)
					.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: corner.alignment)
					// Clear of the navigation bar at the top and the home indicator below.
					.padding(.top, 44)
					.onAppear { model.width = Int(w * scale) }
					.onChange(of: w) { _, now in model.width = Int(now * scale) }
					.transition(.scale(scale: 0.6).combined(with: .opacity))
			}
		}
		.animation(.spring(duration: 0.3), value: model.open)
		.animation(.spring(duration: 0.35), value: processes.showing)
		.fullScreenCover(isPresented: $model.expanded) {
			DesktopFullScreen()
		}
		.onChange(of: scenePhase) { _, phase in model.setActive(phase == .active) }
	}

	/// The card's top-left corner in its corner, for working out where a throw lands.
	private func origin(of w: CGFloat, in size: CGSize) -> CGPoint {
		let h = w * 0.6
		let left = corner == .topLeading || corner == .bottomLeading
		let top = corner == .topLeading || corner == .topTrailing
		return CGPoint(x: left ? 12 : size.width - w - 12, y: top ? 56 : size.height - h - 12)
	}

	private func card(width w: CGFloat) -> some View {
		ZStack(alignment: .topTrailing) {
			CardPicture()
				.overlay(alignment: .bottom) { notice }
			Button {
				model.close()
			} label: {
				Image(systemName: "xmark")
					.font(.caption.weight(.bold))
					.foregroundStyle(.white)
					.frame(width: 28, height: 28)
					.background(.black.opacity(0.55), in: Circle())
			}
			.padding(6)
			.accessibilityLabel("Close the desktop view")
			.accessibilityIdentifier("desktop-close")
		}
		.frame(width: w)
		.background(.black)
		.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
		.overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15)))
		.shadow(color: .black.opacity(0.45), radius: 14, y: 6)
		.contentShape(Rectangle())
		.onTapGesture { if model.image != nil { model.expanded = true } }
		.accessibilityElement(children: .contain)
		.accessibilityLabel("Desktop")
		.accessibilityHint("Tap for full screen. Drag to move, pinch to resize.")
		.accessibilityIdentifier("desktop-card")
	}

	@ViewBuilder private var notice: some View {
		if let note = model.note {
			VStack(spacing: 6) {
				Text(note)
					.font(.caption2)
					.multilineTextAlignment(.center)
				if model.halted {
					Button("Try again") { Task { await model.retry() } }
						.font(.caption.weight(.semibold))
						.buttonStyle(.borderedProminent)
						.controlSize(.mini)
				}
			}
			.foregroundStyle(.white)
			.padding(8)
			.frame(maxWidth: .infinity)
			.background(.black.opacity(0.7))
		}
	}
}

/// The card's picture, in a view of its own: it changes two dozen times a second, and only
/// what reads it is worked out again (not the card, its gestures and its place).
private struct CardPicture: View {
	@Environment(DesktopModel.self) private var model

	var body: some View {
		if let image = model.image {
			Image(uiImage: image)
				.resizable()
				.aspectRatio(contentMode: .fit)
		} else {
			Color.black.aspectRatio(16 / 9, contentMode: .fit)
				.overlay { if model.note == nil { ProgressView().tint(.white) } }
		}
	}
}

/// Full screen's picture, on its own for the same reason: the screen menu stays put.
private struct FullPicture: View {
	@Environment(DesktopModel.self) private var model
	@Environment(\.displayScale) private var scale

	var body: some View {
		if let image = model.image {
			LiveZoomableImage(image: image, detail: model.detail) { part, points in
				model.look(at: part, pixels: Int(points * scale))
			}
			.ignoresSafeArea(edges: .bottom)
		} else {
			ProgressView().tint(.white)
		}
	}
}

/// The desktop full screen: the picture pinches, pans and double-taps to zoom, so text
/// on a big monitor can be read on a phone. Screens are picked from the menu.
struct DesktopFullScreen: View {
	@Environment(DesktopModel.self) private var model
	@Environment(\.displayScale) private var scale

	var body: some View {
		NavigationStack {
			GeometryReader { geo in
				ZStack {
					Color.black.ignoresSafeArea()
					FullPicture()
				}
				.overlay(alignment: .top) {
					if let note = model.note {
						Text(note)
							.font(.footnote)
							.foregroundStyle(.white)
							.padding(10)
							.frame(maxWidth: .infinity)
							.background(.black.opacity(0.7))
					}
				}
				// The phone's longer side in pixels, so turning it needs no new picture.
				// Zooming in fetches its own (`look`).
				// Not onAppear: that runs before the cover has a size, so it asked for 0
				// pixels, which the server rounds up to its smallest picture, 320 (B-40).
				.onChange(of: geo.size, initial: true) { _, size in model.fill(size, scale: scale) }
			}
			.navigationTitle("Desktop")
			.navigationBarTitleDisplayMode(.inline)
			.toolbarBackground(.black, for: .navigationBar)
			.toolbarBackground(.visible, for: .navigationBar)
			.toolbarColorScheme(.dark, for: .navigationBar)
			.toolbar {
				ToolbarItem(placement: .topBarLeading) {
					Button {
						model.expanded = false
					} label: {
						Label("Back to the small view", systemImage: "pip.enter")
					}
					.accessibilityIdentifier("desktop-shrink")
				}
				if model.screens.count > 1 {
					ToolbarItem(placement: .principal) {
						Menu {
							Picker("Screen", selection: Binding(get: { model.screen ?? 0 }, set: { model.pick($0) })) {
								ForEach(model.screens) { s in
									Text("Screen \(s.i + 1)\(s.primary ? " (main)" : "") · \(s.w)×\(s.h)").tag(s.i)
								}
								Text("All screens").tag(-1)
							}
						} label: {
							HStack(spacing: 4) {
								Text(screenName).font(.headline)
								Image(systemName: "chevron.down").font(.caption.weight(.semibold))
							}
						}
						.accessibilityIdentifier("desktop-screen")
					}
				}
				ToolbarItem(placement: .topBarTrailing) {
					Button("Close", role: .cancel) { model.close() }
						.accessibilityIdentifier("desktop-full-close")
				}
			}
		}
	}

	private var screenName: String {
		guard let n = model.screen else { return "Desktop" }
		return n < 0 ? "All screens" : "Screen \(n + 1)"
	}
}
