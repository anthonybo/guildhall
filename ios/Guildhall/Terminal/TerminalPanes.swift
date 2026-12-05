import SwiftUI

/// Another terminal pane in the session's cmux tab: a backlog beside the chat, usually.
/// The browser shows these as a row of chips above the terminal (`web/panes.ts`); so does
/// this. Viewing and tapping only — keys and messages always go to the session's own pane.
struct TerminalPane: Hashable, Sendable {
	let surface: String
	let title: String

	/// Found by title: the backlog plugin's pane is the one these are for, and nothing else
	/// in a tab says what a pane is running.
	var isBacklog: Bool { title.localizedCaseInsensitiveContains("backlog") }
}

/// The chat first and named as such (its own title is usually the conversation's subject,
/// which says nothing about it being the chat), then the rest of the tab. Shown only when
/// the tab has more than the one pane.
struct PaneStrip: View {
	let panes: [TerminalPane]
	let own: String
	@Bindable var model: TerminalModel

	var body: some View {
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 8) {
				chip("Chat", systemImage: "bubble.left", pane: nil)
				ForEach(panes.filter { $0.surface != own }, id: \.surface) { p in
					chip(p.isBacklog ? "Backlog" : p.title, systemImage: p.isBacklog ? "checklist" : "terminal", pane: p.surface)
				}
			}
		}
		.contentMargins(.horizontal, 12, for: .scrollContent)
		.padding(.vertical, 6)
	}

	private func chip(_ name: String, systemImage: String, pane: String?) -> some View {
		let on = model.pane == pane
		return Button {
			model.pane = pane
		} label: {
			Label(name, systemImage: systemImage)
				.font(.subheadline.weight(on ? .semibold : .regular))
				.lineLimit(1)
				.padding(.horizontal, 12)
				.frame(minHeight: 32)
				.background(on ? Color.accentColor.opacity(0.25) : Color(uiColor: .secondarySystemFill), in: Capsule())
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(on ? .isSelected : [])
		.accessibilityIdentifier(pane == nil ? "pane-chat" : "pane-\(name)")
	}
}

/// The Backlog key: everything the backlog plugin offers, one press away. Shown where
/// `/backlog` exists (the server lists the plugin's commands) or a backlog pane is open.
struct BacklogKey: View {
	@Bindable var model: TerminalModel
	/// The tab's backlog pane, if one is open.
	let pane: TerminalPane?

	var body: some View {
		Menu {
			if let pane {
				Button(model.pane == pane.surface ? "Back to the Chat" : "Show the Backlog",
				       systemImage: model.pane == pane.surface ? "bubble.left" : "checklist") {
					model.pane = model.pane == pane.surface ? nil : pane.surface
				}
			}
			Button("Open in the Session", systemImage: "rectangle.righthalf.inset.filled") {
				Task { await model.run("/backlog") }
			}
			// What opens with each new session in this project, kept per project by the
			// plugin (`.claude/backlog-view.json`); it does not say which is set, so neither
			// does this.
			Section("Opens with each session") {
				ForEach(Self.views, id: \.0) { view, label in
					Button(label) { Task { await model.run("/backlog-view \(view)") } }
				}
			}
		} label: {
			Label("Backlog", systemImage: "checklist")
				.labelStyle(.titleAndIcon)
				.font(.subheadline.weight(.medium))
				.lineLimit(1)
				.padding(.horizontal, 14)
		}
		.disabled(model.halted || model.sending)
		.accessibilityIdentifier("key-backlog")
	}

	static let views = [("pane", "Its Own Pane"), ("panel", "A Panel in the Session"), ("both", "Both"), ("off", "Neither")]

	/// Whether the key belongs on this screen.
	static func offered(commands: [SlashCommand]?, pane: TerminalPane?) -> Bool {
		pane != nil || commands?.contains { $0.name == "backlog" } == true
	}
}

extension TerminalModel {
	/// Send a slash command as a message, without losing what was being typed: the box is
	/// borrowed for the send and given back, whether it went or failed (a failure says so
	/// in the note, as for any message).
	func run(_ command: String) async {
		let kept = draft
		draft = command
		await send()
		draft = kept
	}
}
