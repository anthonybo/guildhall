import SwiftUI

/// The live session list: sections by whose move it is, a banner when the data is
/// not current, and an empty state that says what to do.
struct SessionListView: View {
	@Environment(SessionStore.self) private var store
	@Environment(AppRouter.self) private var router

	var body: some View {
		Group {
			if store.sessions.isEmpty {
				empty
			} else {
				list
			}
		}
		.safeAreaInset(edge: .top, spacing: 0) {
			if let banner = FeedBanner.Content(store.status, lastError: store.lastError) {
				FeedBanner(content: banner, receivedAt: store.receivedAt)
			}
		}
	}

	private var list: some View {
		// Ages tick on their own clock, not the feed's (API.md §2): an idle office
		// pushes twice a minute, and "now" should not stay "now" for 30 s.
		TimelineView(.periodic(from: .now, by: 15)) { context in
			List {
				if let link = router.rejectedLink {
					Section {
						Label("That link could not be opened: \(link.absoluteString)", systemImage: "link.badge.plus")
							.foregroundStyle(.secondary)
					}
				}
				ForEach(SessionSection.make(store.sessions)) { section in
					Section(section.group.title) {
						ForEach(section.sessions) { session in
							row(session, now: context.date)
						}
					}
				}
			}
			.listStyle(.insetGrouped)
			.refreshable { await store.refresh() }
		}
	}

	@ViewBuilder private func row(_ session: Session, now: Date) -> some View {
		let age = Age.seconds(stale: session.stale, receivedAt: store.receivedAt, now: now)
		if let id = SessionID(session.id) {
			NavigationLink(value: Route.session(id)) {
				SessionRow(session: session, age: age)
			}
		} else {
			// An id the app cannot route to (neither a UUID nor starting-<pid>): shown,
			// so the list is complete, but not openable.
			SessionRow(session: session, age: age)
		}
	}

	@ViewBuilder private var empty: some View {
		ScrollView {
			ContentUnavailableView {
				Label("Sessions will appear here", systemImage: "building.columns")
			} description: {
				if let link = router.rejectedLink {
					Text("That link could not be opened: \(link.absoluteString)")
				} else {
					Text(emptyDescription)
				}
			} actions: {
				if store.status == .notConfigured {
					Button("Open Settings") { router.show(.settings) }
						.buttonStyle(.borderedProminent)
				}
			}
			.padding(.top, 60)
		}
		.refreshable { await store.refresh() }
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

/// One session: its name, a state badge, what it is doing, and how long ago.
struct SessionRow: View {
	let session: Session
	let age: TimeInterval?

	var body: some View {
		let style = StateStyle(session.state)
		HStack(alignment: .top, spacing: 12) {
			Image(systemName: style.symbol)
				.font(.title3)
				.foregroundStyle(style.color)
				.frame(width: 28)
				.accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 3) {
				HStack(alignment: .firstTextBaseline) {
					Text(session.displayName)
						.font(.headline)
						.lineLimit(1)
					Spacer(minLength: 8)
					if let age {
						Text(Age.short(age))
							.font(.subheadline)
							.foregroundStyle(.secondary)
							.monospacedDigit()
					}
				}
				// Left out where it only repeats the section header ("Needs you" under
				// "Needs you"); kept where it tells rows in one section apart (an error
				// among questions, review among done). VoiceOver still hears it below.
				if style.label != SessionGroup(session.state).title {
					Text(style.label)
						.font(.caption.weight(.semibold))
						.foregroundStyle(style.color)
				}
				if let title = session.title, !title.isEmpty, title != session.displayName {
					Text(title)
						.font(.subheadline)
						.lineLimit(1)
				}
				if let activity = session.activity {
					Text(activity)
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.lineLimit(2)
				}
			}
		}
		.padding(.vertical, 2)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(spoken(style))
		.accessibilityIdentifier("session-row")
	}

	/// One sentence, in the order someone scanning by ear wants it.
	private func spoken(_ style: StateStyle) -> String {
		var parts = [session.displayName, style.label]
		if let activity = session.activity { parts.append(activity) }
		if let age { parts.append("last active \(Age.spoken(age))") }
		return parts.joined(separator: ", ")
	}
}
