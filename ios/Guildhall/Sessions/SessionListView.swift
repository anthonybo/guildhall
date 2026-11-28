import SwiftUI

/// The live session list: every session's worker from the office, grouped by whose move it
/// is, a banner when the data is not current, and an empty state that says what to do.
///
/// A scroll view of its own rather than a `List`: an inset-grouped list draws every
/// section as the same white slab, and the point of this screen is that a session waiting
/// on you does not look like one that finished yesterday. Rows are still buttons that push
/// with the system's highlight, and pull to refresh and swipe back are the system's.
struct SessionListView: View {
	@Environment(SessionStore.self) private var store
	@Environment(AppRouter.self) private var router
	@Environment(\.scenePhase) private var scenePhase
	/// Whether this screen is the one on top. A pushed terminal keeps it in the tree, and
	/// its workers would go on typing behind it.
	@State private var onScreen = false
	/// The rows' sprite slot, scaled the same way, so a divider starts where the text does.
	@ScaledMetric(relativeTo: .body) private var slot = SessionRowSize.slotWidth

	var body: some View {
		Group {
			if store.sessions.isEmpty {
				empty
			} else {
				list
			}
		}
		.background(Color(.systemGroupedBackground))
		.safeAreaInset(edge: .top, spacing: 0) {
			if let banner = FeedBanner.Content(store.status, lastError: store.lastError) {
				FeedBanner(content: banner, receivedAt: store.receivedAt)
			}
		}
		.onAppear { onScreen = true }
		.onDisappear { onScreen = false }
	}

	private var list: some View {
		// Ages tick on their own clock, not the feed's (API.md §2): an idle office
		// pushes twice a minute, and "now" should not stay "now" for 30 s.
		TimelineView(.periodic(from: .now, by: 15)) { context in
			ScrollView {
				LazyVStack(alignment: .leading, spacing: 0) {
					if let link = router.rejectedLink {
						Label("That link could not be opened: \(link.absoluteString)", systemImage: "link.badge.plus")
							.font(.subheadline)
							.foregroundStyle(.secondary)
							.padding(14)
							.frame(maxWidth: .infinity, alignment: .leading)
							.background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
							.padding(.top, 8)
					}
					ForEach(SessionSection.make(store.sessions)) { section in
						header(section.group)
						sectionBody(section, now: context.date)
					}
				}
				.padding(.horizontal, 16)
				.padding(.bottom, 24)
			}
			.refreshable { await store.refresh() }
		}
	}

	private func header(_ group: SessionGroup) -> some View {
		Text(group.title)
			.font(.subheadline.weight(.semibold))
			.foregroundStyle(.secondary)
			.padding(.leading, 4)
			.padding(.top, 20)
			.padding(.bottom, 8)
			.accessibilityAddTraits(.isHeader)
	}

	@ViewBuilder private func sectionBody(_ section: SessionSection, now: Date) -> some View {
		let size = SessionRowSize(section.group)
		if size == .card {
			// A card each: every one of these is a separate thing to answer.
			VStack(spacing: 12) {
				ForEach(section.sessions) { session in
					link(session, size: size, now: now)
						.background(Color(.secondarySystemGroupedBackground))
						.clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
				}
			}
		} else {
			VStack(spacing: 0) {
				ForEach(Array(section.sessions.enumerated()), id: \.element.id) { index, session in
					if index > 0 {
						// Inset to where the text starts, as a grouped list does.
						Divider().padding(.leading, SessionRowSize.sidePadding + slot + SessionRowSize.textGap)
					}
					link(session, size: size, now: now)
				}
			}
			.background(Color(.secondarySystemGroupedBackground))
			.clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
		}
	}

	@ViewBuilder private func link(_ session: Session, size: SessionRowSize, now: Date) -> some View {
		let age = Age.seconds(stale: session.stale, receivedAt: store.receivedAt, now: now)
		let row = SessionRow(session: session, age: age, size: size, active: onScreen && scenePhase == .active)
		if let id = SessionID(session.id) {
			NavigationLink(value: Route.session(id)) { row }
				.buttonStyle(SessionRowPressStyle())
		} else {
			// An id the app cannot route to (neither a UUID nor starting-<pid>): shown,
			// so the list is complete, but not openable.
			row
		}
	}

	@ViewBuilder private var empty: some View {
		// In a scroll view only so pull-to-refresh works here too. At least the screen's
		// height, so it sits centered as the system draws it, but free to grow past it: an
		// exact screen height clipped "Open Settings" out of reach at accessibility text
		// sizes (found in review).
		GeometryReader { screen in
		ScrollView {
			ContentUnavailableView {
				Label {
					Text("Sessions will appear here")
				} icon: {
					// A worker from the office standing by, at 4 pt a sprite pixel: the
					// people who will fill this list, not a bank's columns.
					CharacterView(look: CharacterLook(standing: 0), id: "empty", scale: 4, rows: 24, active: false)
				}
			} description: {
				if let link = router.rejectedLink {
					Text("That link could not be opened: \(link.absoluteString)")
				} else {
					Text(emptyDescription)
				}
			} actions: {
				if store.status == .notConfigured {
					// Bordered, not prominent: a prominent button keeps white text on
					// any tint, and white on dark mode's light gold is about 1.4:1.
					Button("Open Settings") { router.show(.settings) }
						.buttonStyle(.bordered)
				}
			}
			.frame(maxWidth: .infinity, minHeight: screen.size.height)
		}
		.refreshable { await store.refresh() }
		}
	}

	private var emptyDescription: String {
		switch store.status {
		case .notConfigured: "Add your guildhall server and passcode in Settings to get started."
		case .connecting: "Connecting…"
		case .live, .polling: "No Claude Code sessions are running on the Mac."
		case .offline, .paused, .stopped: "The list will fill in once the Mac answers."
		}
	}
}
