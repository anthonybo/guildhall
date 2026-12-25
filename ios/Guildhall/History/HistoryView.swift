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
	/// The message open in the Select Text sheet.
	@State private var selecting: SelectedText?
	/// Whether the last row is on screen, so new replies are followed only by someone
	/// already at the bottom; someone reading further up stays where they are.
	@State private var atBottom = true
	/// The first row when an older page was asked for, to put back once it is in.
	@State private var keep: String?
	/// On top of the navigation stack, between onAppear and onDisappear.
	@State private var visible = false
	@Environment(\.scenePhase) private var scenePhase
	/// The session's name and worker for the title, with "History" under them; without a
	/// name the title is plain "History".
	private let title: String?
	private let look: CharacterLook?
	private let sessionID: String

	init(sessionID: String, api: TranscriptAPI, title: String? = nil, look: CharacterLook? = nil) {
		self.title = title
		self.look = look
		self.sessionID = sessionID
		guard let id = SessionID(sessionID) else { return }
		_model = State(initialValue: HistoryModel(sessionID: id, api: api))
		_images = State(initialValue: HistoryImages(api: api, sessionID: id))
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
		.toolbar {
			if let title {
				ToolbarItem(placement: .principal) {
					SessionTitle(title: title, caption: "History", look: look, id: sessionID, active: visible)
				}
			}
		}
		.sheet(item: $selecting) { SelectTextSheet(text: $0.text) }
		.onAppear {
			visible = true
			model?.start()
		}
		.onDisappear {
			visible = false
			model?.stop()
		}
		// Only while somebody is looking: nobody reads a history in the background, and
		// iOS would suspend the requests anyway. Back in front it catches up at once —
		// if it is the screen on top; anything pushed over it keeps it in the tree, and
		// starting it there is a second control poll nobody sees (as the terminal under
		// this one did).
		.onChange(of: scenePhase) { _, phase in
			if phase != .active {
				model?.stop()
			} else if visible {
				model?.start()
			}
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
				// Every row at its real height, not a lazy stack. A lazy one guesses the heights
				// of rows it has not drawn, one long reply throws the guess far off, and opening
				// at the bottom then often drew no rows at all: a black screen (B-47). Pictures,
				// the costly part, still load only near the screen (`HistoryImageView`).
				VStack(alignment: .leading, spacing: 12) {
					top(model, proxy)
					ForEach(model.rows) { row in
						HistoryRowView(row: row, images: images, expanded: $expanded, selecting: $selecting)
							.id(row.id)
					}
					Color.clear
						.frame(height: 1)
						.id(Self.bottom)
						// Where it is, not `onAppear`: outside a lazy stack that comes once.
						.onGeometryChange(for: Bool.self) { Self.nearScreen($0, within: 40) } action: { atBottom = $0 }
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
			// An older page is in: the reader's row back at the top. From here and not right
			// after the read, when the row had not moved yet: the scroll did nothing, and the
			// new page then pushed what was being read far down.
			.onChange(of: model.pages.first?.key) { old, _ in
				guard old != nil, let keep, !atBottom else { return }
				proxy.scrollTo(keep, anchor: .top)
			}
			.onChange(of: model.appended) { _, _ in
				guard atBottom else { return }
				withAnimation { proxy.scrollTo(Self.bottom, anchor: .bottom) }
			}
		}
	}

	private static let bottom = "history-bottom"

	/// Whether a row is on the scroll view's screen, or within `margin` points of it.
	nonisolated static func nearScreen(_ row: GeometryProxy, within margin: CGFloat) -> Bool {
		guard let screen = row.bounds(of: .scrollView) else { return false }
		return screen.insetBy(dx: 0, dy: -margin).intersects(CGRect(origin: .zero, size: row.size))
	}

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
				// On nearing the screen, not `onAppear`: with every row drawn, that comes on
				// opening, and would read the whole conversation back page by page.
				.onGeometryChange(for: Bool.self) { Self.nearScreen($0, within: 0) } action: { near in
					guard near else { return }
					// The row the reader is looking at, put back at the top once the page
					// above it lands — or reading upward would jump on every page. Not when
					// the bottom is on screen too: then the whole history fits, there is no
					// place to hold, and scrolling to the top row would leave the bottom.
					keep = model.rows.first?.id
					Task { await model.loadOlder() }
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
