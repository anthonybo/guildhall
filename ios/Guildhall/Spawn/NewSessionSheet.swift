import SwiftUI

/// Open a session from the phone: reopen one that was closed, start an empty one in a
/// project, or make a new project and start there (`web/newsession.ts`).
///
/// Deliberately not a prompt box. A start opens an empty session and its terminal, and
/// the idea is typed in there through the same guarded send as every other message —
/// which is also what lets Claude Code name the session from that first message.
///
/// Reads the API and the live feed from `SessionStore` in the environment. When the new
/// session appears, the sheet dismisses itself and calls `onOpened` with its id.
struct NewSessionSheet: View {
	let onOpened: (SessionID) -> Void

	init(onOpened: @escaping (SessionID) -> Void) { self.onOpened = onOpened }

	@Environment(SessionStore.self) private var store
	@Environment(\.dismiss) private var dismiss
	@Environment(\.scenePhase) private var scenePhase
	@State private var model: NewSessionModel?
	@State private var showAllClosed = false

	var body: some View {
		NavigationStack {
			content
				.navigationTitle("Open a session")
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .cancellationAction) {
						Button("Close") {
							model?.stopWaiting()
							dismiss()
						}
						.accessibilityIdentifier("new-session-close")
					}
				}
		}
		.task {
			guard model == nil, let api = store.api else { return }
			let made = NewSessionModel(spawner: SpawnAPI(api))
			model = made
			await made.load()
		}
		.onChange(of: store.sessions) { _, sessions in found(model?.observe(sessions, receivedAt: store.receivedAt)) }
		// A tick as well as the feed: an idle office pushes twice a minute, and the give-up
		// should not wait for the next push to be said.
		.task(id: model?.waiting) {
			while !Task.isCancelled, model?.waiting != nil {
				try? await Task.sleep(for: .seconds(1))
				found(model?.observe(store.sessions, receivedAt: store.receivedAt))
			}
		}
		// Background only, as the feed does: `.inactive` is Control Center or the app
		// switcher passing over, and the clock should not stop for those.
		.onChange(of: scenePhase) { _, phase in
			if phase == .background { model?.pauseClock() } else { model?.resumeClock() }
		}
	}

	private func found(_ id: SessionID?) {
		guard let id else { return }
		dismiss()
		onOpened(id)
	}

	@ViewBuilder private var content: some View {
		if store.api == nil {
			ContentUnavailableView("Not connected", systemImage: "wifi.slash",
				description: Text("Add the Mac's address and passcode in Settings."))
		} else if let model {
			if let message = model.gaveUp {
				ContentUnavailableView {
					Label("Not up yet", systemImage: "clock.badge.questionmark")
				} description: {
					Text(message)
				} actions: {
					Button("Back to the list") { model.dismissGaveUp() }
				}
			} else if model.waiting != nil {
				waitingView(model)
			} else {
				switch model.phase {
				case .loading:
					ProgressView("Loading projects…")
				case .failed(let message):
					ContentUnavailableView {
						Label("Cannot list projects", systemImage: "exclamationmark.triangle")
					} description: {
						Text(message)
					} actions: {
						Button("Try again") { Task { await model.retry() } }
					}
				case .ready:
					list(model)
				}
			}
		} else {
			ProgressView()
		}
	}

	private func waitingView(_ model: NewSessionModel) -> some View {
		VStack(spacing: 16) {
			ProgressView()
				.controlSize(.large)
			Text("\(model.waitingFor ?? "Starting")…")
				.font(.headline)
			// Said, so half a minute of spinner does not read as hung.
			Text("Claude takes about half a minute to come up. Its terminal opens here as soon as it does.")
				.font(.subheadline)
				.foregroundStyle(.secondary)
				.multilineTextAlignment(.center)
		}
		.padding(32)
		.accessibilityIdentifier("new-session-waiting")
	}

	private func list(_ model: NewSessionModel) -> some View {
		let busy = model.sending != nil
		return List {
			if let notice = model.notice {
				Section {
					Label(notice, systemImage: "exclamationmark.circle")
						.foregroundStyle(.red)
						.accessibilityIdentifier("new-session-notice")
				}
			}
			closedSection(model)
			Section {
				ForEach(model.projects) { project in
					Button {
						Task { await model.start(.new(dir: project.dir), label: "Starting in \(project.label)") }
					} label: {
						ProjectRow(project: project, starting: model.sending == .new(dir: project.dir))
					}
					// Names, not links: the tint on every row read as a page of hyperlinks.
					.tint(.primary)
				}
				NavigationLink("New project…") { NewProjectForm(model: model) }
					.accessibilityIdentifier("new-project")
			} header: {
				Text("Projects")
			} footer: {
				Text("Starts an empty session. Type your idea into it and it names itself.")
			}
		}
		.listStyle(.insetGrouped)
		.disabled(busy)
		.refreshable { await model.load() }
	}

	@ViewBuilder private func closedSection(_ model: NewSessionModel) -> some View {
		if !model.closed.isEmpty || model.closedNote != nil {
			// The ones still in a tab first and all of them (they can be seen on the Mac, so
			// leaving one out reads as lost); of the rest, the latest few. Twelve rows of two
			// lines pushed the projects off a phone screen in the browser.
			let inTab = model.closed.filter { $0.tab != nil }
			let gone = model.closed.filter { $0.tab == nil }
			let shown = inTab + (showAllClosed ? gone : Array(gone.prefix(3)))
			Section {
				if let note = model.closedNote {
					// Orange on the symbol only: orange text on white is near 2:1.
					Label {
						Text(note).foregroundStyle(.secondary)
					} icon: {
						Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
					}
				}
				// The timeline inside each row, not around the ForEach: around it, List took
				// all the rows for one and drew them as a single block (seen in the simulator).
				ForEach(shown) { item in
					Button {
						Task { await model.start(.reopen(dir: item.cwd, id: item.id), label: "Reopening \(item.proj)") }
					} label: {
						TimelineView(.periodic(from: .now, by: 30)) { context in
							ClosedRow(item: item, now: context.date, starting: model.sending == .reopen(dir: item.cwd, id: item.id))
						}
					}
					.tint(.primary)
				}
				if shown.count < model.closed.count {
					Button("Show \(model.closed.count - shown.count) more closed") { showAllClosed = true }
				}
			} header: {
				Text("Recently closed")
			} footer: {
				Text("Reopening picks up the same conversation, where it left off.")
			}
		}
	}
}

private struct ProjectRow: View {
	let project: SpawnAPI.Project
	let starting: Bool

	var body: some View {
		HStack {
			Text(project.label)
				.foregroundStyle(.primary)
				.lineLimit(1)
			Spacer()
			if starting {
				ProgressView()
			} else if project.live {
				// Starting a second session somewhere already busy is allowed, but rarely
				// what was meant from a phone.
				Text("already running")
					.font(.caption)
					.foregroundStyle(.secondary)
			}
		}
	}
}

private struct ClosedRow: View {
	let item: SpawnAPI.ClosedSession
	let now: Date
	let starting: Bool

	private var age: TimeInterval { max(0, now.timeIntervalSince1970 - item.at / 1000) }

	var body: some View {
		HStack(alignment: .center, spacing: 12) {
			// The worker the home list draws, at its compact size: these are the same
			// people, gone home. The look comes from the id (`CharacterLook(closed:)`
			// says why the server cannot supply one).
			CharacterView(look: CharacterLook(closed: item.id), id: item.id, scale: SessionRowSize.compact.spriteScale,
			              rows: SessionRowSize.compact.spriteRows, active: false)
				.padding(2)
				// Concentric with the section, whose rows sit 16 pt in from its edge.
				.background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: Theme.innerRadius(padding: 16), style: .continuous))
			text
		}
	}

	private var text: some View {
		VStack(alignment: .leading, spacing: 2) {
			HStack(alignment: .firstTextBaseline) {
				Text(item.proj)
					.font(.headline)
					.foregroundStyle(.primary)
					.lineLimit(1)
				// The number, as the browser shows it: it is the key that finds the tab in cmux.
				if let tab = item.tab {
					Text("reopens in tab \(tab)")
						.font(.caption)
						.foregroundStyle(.secondary)
				}
				Spacer()
				if starting {
					ProgressView()
				} else {
					Text(Age.short(age))
						.font(.caption)
						.foregroundStyle(.secondary)
						.accessibilityLabel(Age.spoken(age))
				}
			}
			// The title is what tells closed sessions apart: several share a project.
			if !item.title.isEmpty {
				Text(item.title)
					.font(.subheadline)
					.foregroundStyle(.secondary)
					.lineLimit(2)
			}
		}
	}
}
