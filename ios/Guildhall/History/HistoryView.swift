import SwiftUI

/// A session's conversation as it was written, read back from its transcript on the
/// Mac: newest at the bottom, older pages loading as you scroll up, new replies
/// arriving while it is open. The public entry to this folder.
///
/// A second view beside the terminal, not a replacement for it. The terminal cannot
/// show history — Claude Code draws on the alternate screen, where cmux's emulator
/// keeps no scrollback at all (`web/transcript.ts:4-13`) — and this cannot answer a
/// prompt. One is for acting, this one is for reading.
///
/// Give it `.id(sessionID)` where it is shown if the same view can be reused for
/// another session; the model belongs to one session for its whole life.
struct HistoryView: View {
	@State private var model: HistoryModel?
	@State private var images: HistoryImages?
	/// Which runs, steps and thoughts are open, by row id (see `HistoryRowView`).
	@State private var expanded: Set<String> = []
	/// Whether the last row is on screen, so new replies are followed only by someone
	/// already at the bottom; someone reading further up stays where they are.
	@State private var atBottom = true
	@Environment(\.scenePhase) private var scenePhase

	init(sessionID: String, api: TranscriptAPI) {
		guard let id = SessionID(sessionID) else { return }
		_model = State(initialValue: HistoryModel(sessionID: id, api: api))
		_images = State(initialValue: HistoryImages(api: api, sessionID: id))
	}

	/// From what `SessionScreen` already holds: the store's `ControlAPI`, whose
	/// `GuildhallAPI` carries the control latch this shares with the terminal.
	init(sessionID: String, control: ControlAPI) {
		self.init(sessionID: sessionID, api: TranscriptAPI(control.api))
	}

	var body: some View {
		Group {
			if let model, let images {
				content(model, images)
			} else {
				ContentUnavailableView("Not a session", systemImage: "questionmark.bubble", description: Text("This link does not name a session."))
			}
		}
		.navigationTitle("History")
		.navigationBarTitleDisplayMode(.inline)
		.onAppear { model?.start() }
		.onDisappear { model?.stop() }
		// Only while somebody is looking: nobody reads a history in the background, and
		// iOS would suspend the requests anyway. Back in front it catches up at once.
		.onChange(of: scenePhase) { _, phase in
			if phase == .active { model?.start() } else { model?.stop() }
		}
	}

	@ViewBuilder private func content(_ model: HistoryModel, _ images: HistoryImages) -> some View {
		if model.rows.isEmpty {
			switch model.status {
			case .stopped(let message):
				stopped(model, message)
			case .trouble(let message):
				ContentUnavailableView {
					Label(message, systemImage: "wifi.exclamationmark")
				} description: {
					Text("Trying again.")
				}
			case .live:
				ContentUnavailableView("Nothing said yet", systemImage: "bubble.left.and.bubble.right")
			case .loading:
				ProgressView("Reading the conversation…")
			}
		} else {
			list(model, images)
				.overlay(alignment: .top) { banner(model) }
		}
	}

	private func list(_ model: HistoryModel, _ images: HistoryImages) -> some View {
		ScrollViewReader { proxy in
			ScrollView {
				LazyVStack(alignment: .leading, spacing: 12) {
					top(model, proxy)
					ForEach(model.rows) { row in
						HistoryRowView(row: row, images: images, expanded: $expanded)
							.id(row.id)
					}
					Color.clear
						.frame(height: 1)
						.id(Self.bottom)
						.onAppear { atBottom = true }
						.onDisappear { atBottom = false }
				}
				.padding(.horizontal, 16)
				.padding(.vertical, 8)
			}
			.defaultScrollAnchor(.bottom)
			// A newest page read (on opening, or after a reset) starts at the bottom,
			// where the conversation is now.
			.onChange(of: model.pages.last?.key) { _, _ in
				proxy.scrollTo(Self.bottom, anchor: .bottom)
			}
			.onChange(of: model.appended) { _, _ in
				guard atBottom else { return }
				withAnimation { proxy.scrollTo(Self.bottom, anchor: .bottom) }
			}
		}
	}

	private static let bottom = "history-bottom"

	/// The top of what has been read: the start of the conversation, or the trigger
	/// that reads the page before it.
	@ViewBuilder private func top(_ model: HistoryModel, _ proxy: ScrollViewProxy) -> some View {
		if model.exhausted {
			Text("The beginning of this conversation")
				.font(.caption)
				.foregroundStyle(.secondary)
				.frame(maxWidth: .infinity)
				.padding(.vertical, 8)
		} else {
			ProgressView()
				.frame(maxWidth: .infinity)
				.padding(.vertical, 8)
				// A new identity per cursor, so this appears again after each page. A page
				// too short to fill the screen leaves it on screen, and without a fresh
				// `onAppear` the history would just end there with no sign there was more
				// (`web/transcript.ts:219-223`). A failed read keeps the cursor, so it does
				// not turn into a retry loop.
				.id("history-top-\(model.cursor.map(String.init) ?? "none")")
				.onAppear {
					// The row the reader is looking at, put back at the top once the page
					// above it lands — or reading upward would jump on every page. Not when
					// the bottom is on screen too: then the whole history fits, there is no
					// place to hold, and scrolling to the top row would leave the bottom.
					let keep = model.rows.first?.id
					Task {
						await model.loadOlder()
						if let keep, !atBottom { proxy.scrollTo(keep, anchor: .top) }
					}
				}
		}
	}

	/// What went wrong, over a history already shown: what was read stays (it is still
	/// true), with one line saying what is wrong.
	@ViewBuilder private func banner(_ model: HistoryModel) -> some View {
		switch model.status {
		case .trouble(let message), .stopped(let message):
			Label(message, systemImage: model.halted ? "lock.fill" : "wifi.exclamationmark")
				.font(.footnote)
				.padding(.horizontal, 12)
				.padding(.vertical, 6)
				.background(.thinMaterial, in: Capsule())
				.padding(.top, 6)
				.accessibilityIdentifier("history-trouble")
		default:
			EmptyView()
		}
	}

	private func stopped(_ model: HistoryModel, _ message: String) -> some View {
		ContentUnavailableView {
			Label(message, systemImage: "lock.fill")
		} description: {
			Text("Nothing more will be read until this is fixed.")
		} actions: {
			Button("Try again") { model.resume() }
		}
	}
}
