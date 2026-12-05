import SwiftUI

/// Another terminal pane in the session's cmux tab: a backlog beside the chat, usually.
/// The browser shows these as a row of chips above the terminal (`web/panes.ts`); so does
/// this. Viewing and tapping only — keys and messages always go to the session's own pane.
struct TerminalPane: Hashable, Sendable {
	let surface: String
	let title: String
	/// Where its shell is. Nil from an older server, and then nothing can be said about
	/// which session a pane belongs to.
	var dir: String? = nil

	/// Found by title: the backlog plugin's pane is the one these are for, and nothing else
	/// in a tab says what a pane is running.
	var isBacklog: Bool { title.localizedCaseInsensitiveContains("backlog") }

	/// The same project as `other`: one folder inside the other, since Claude can be a
	/// level down from where the backlog opened.
	func sameProject(as other: TerminalPane?) -> Bool {
		guard let a = dir, let b = other?.dir else { return false }
		return a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
	}

	/// What its chip says. Another project's backlog is named for that project, or a tab
	/// holding several sessions shows one "Backlog" that reads as everybody's.
	func chipName(own: TerminalPane?) -> String {
		guard isBacklog else { return title }
		guard let dir, own?.dir != nil, !sameProject(as: own) else { return "Backlog" }
		return "Backlog · \((dir as NSString).lastPathComponent)"
	}
}

/// The chat first and named as such (its own title is usually the conversation's subject,
/// which says nothing about it being the chat), joined in one tinted pill to the panes of
/// its own project, its backlog first. The rest of the tab comes after a rule, plain.
///
/// Measured on a tab of five terminals (three projects): in tab order the backlog was the
/// last chip, past the edge, with nothing to say whose it was.
struct PaneStrip: View {
	let panes: [TerminalPane]
	let own: String
	@Bindable var model: TerminalModel

	/// The session's own panes and the rest, each in the order shown.
	static func arrange(_ panes: [TerminalPane], own: String) -> (mine: [TerminalPane], others: [TerminalPane]) {
		let me = panes.first { $0.surface == own }
		let rest = panes.filter { $0.surface != own }
		let mine = rest.filter { $0.sameProject(as: me) }
		// Stable: backlogs first, otherwise the tab's order.
		let sorted = mine.filter(\.isBacklog) + mine.filter { !$0.isBacklog }
		return (sorted, rest.filter { !$0.sameProject(as: me) })
	}

	/// The session's own backlog, for the Backlog key: never another project's in the same
	/// tab. Any backlog when the server does not say where panes are (before 0.16.2).
	static func backlog(of panes: [TerminalPane], own: String?) -> TerminalPane? {
		let me = panes.first { $0.surface == own }
		let backlogs = panes.filter { $0.isBacklog && $0.surface != own }
		guard me?.dir != nil else { return backlogs.first }
		return backlogs.first { $0.sameProject(as: me) }
	}

	var body: some View {
		let me = panes.first { $0.surface == own }
		let (mine, others) = Self.arrange(panes, own: own)
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 10) {
				// One pill: the session and what belongs to it, so the connection is drawn
				// rather than left to be guessed from the order.
				HStack(spacing: 2) {
					chip("Chat", systemImage: "bubble.left", pane: nil, joined: true)
					ForEach(mine, id: \.surface) { p in
						Image(systemName: "link")
							.font(.caption2.weight(.bold))
							.foregroundStyle(Color.accentColor)
							.accessibilityHidden(true)
						chip(p.chipName(own: me), systemImage: p.isBacklog ? "checklist" : "terminal", pane: p.surface, joined: true)
					}
				}
				.padding(2)
				.background(Color.accentColor.opacity(0.12), in: Capsule())
				.overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1))
				.accessibilityElement(children: .contain)
				.accessibilityLabel("This session")
				if !others.isEmpty {
					Rectangle().fill(.separator).frame(width: 1, height: 22)
					ForEach(others, id: \.surface) { p in
						chip(p.chipName(own: me), systemImage: p.isBacklog ? "checklist" : "terminal", pane: p.surface, joined: false)
					}
				}
			}
		}
		.contentMargins(.horizontal, 12, for: .scrollContent)
		.padding(.vertical, 6)
	}

	private func chip(_ name: String, systemImage: String, pane: String?, joined: Bool) -> some View {
		let on = model.pane == pane
		let fill: Color = on ? Color.accentColor.opacity(0.3) : joined ? .clear : Color(uiColor: .secondarySystemFill)
		return Button {
			model.pane = pane
		} label: {
			Label(name, systemImage: systemImage)
				.font(.subheadline.weight(on ? .semibold : .regular))
				.lineLimit(1)
				.padding(.horizontal, 12)
				.frame(minHeight: 32)
				.background(fill, in: Capsule())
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
