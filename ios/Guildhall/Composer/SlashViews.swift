import SwiftUI

/// The slash button: every command this session can run, in a sheet.
///
/// The inline menu below opens only once "/" is typed, which nobody finds by looking,
/// and when the list failed to load it said so in a caption only that menu showed. A
/// button is where an iPhone user looks for a list of things to pick from.
struct SlashButton: View {
	let composer: ComposerModel
	let disabled: Bool
	@State private var open = false

	var body: some View {
		Button {
			open = true
		} label: {
			// The character itself: `slash.circle` reads as a "not allowed" sign at this
			// size, and "/" is what the person would otherwise type to get the list.
			Text("/")
				// Bold: at semibold the gold stroke was a hairline next to the paperclip.
				.font(.title2.weight(.bold))
				// Capped for the fixed 44 pt frame, like Send's disc beside it.
				.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
				.frame(width: 44, height: 44)
				.contentShape(Rectangle())
		}
		.buttonStyle(.borderless)
		.disabled(disabled)
		.accessibilityLabel("Slash commands")
		.accessibilityIdentifier("slash-button")
		.sheet(isPresented: $open) {
			// Full height only: at the medium detent iOS 26 floats the sheet as translucent
			// glass over the terminal, and gray rows over a busy screen were hard to read.
			// A list of forty-odd commands wants the room anyway.
			SlashCommandSheet(composer: composer)
		}
	}
}

/// The full list, grouped by where each command comes from, with a search field.
/// A tap puts `/name ` into the message and closes the sheet; it never sends, for the
/// reason `ComposerModel.pick` gives.
struct SlashCommandSheet: View {
	let composer: ComposerModel
	@State private var search = ""
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		NavigationStack {
			content
				.navigationTitle("Slash Commands")
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .cancellationAction) {
						Button("Cancel") { dismiss() }
							.accessibilityIdentifier("slash-sheet-cancel")
					}
				}
				.searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search commands")
				.autocorrectionDisabled()
				.textInputAutocapitalization(.never)
		}
		.task { await composer.loadCommands() }
		.accessibilityIdentifier("slash-sheet")
	}

	@ViewBuilder private var content: some View {
		if composer.commands == nil, composer.loadingCommands || composer.commandsError == nil {
			ProgressView("Loading commands…")
				.frame(maxWidth: .infinity, maxHeight: .infinity)
		} else if composer.commands == nil, let error = composer.commandsError {
			ContentUnavailableView {
				Label("Commands Unavailable", systemImage: "wifi.exclamationmark")
			} description: {
				Text(error)
			} actions: {
				Button("Retry") { Task { await composer.loadCommands() } }
					.buttonStyle(.bordered)
					.accessibilityIdentifier("slash-retry")
			}
		} else if composer.commands?.isEmpty == true {
			ContentUnavailableView(
				"No Commands", systemImage: "slash.circle",
				description: Text("No commands were found on this machine."))
		} else {
			let sections = composer.sections(search: search)
			if sections.isEmpty {
				ContentUnavailableView.search(text: search)
			} else {
				List {
					ForEach(sections) { section in
						Section(section.title) {
							// The tag only where the heading covers more than one scope (skills
							// and commands share one): under "Built In", "built-in" on every
							// row was the same word forty times.
							ForEach(section.commands, id: \.self) { row($0, scope: section.scopes.count > 1) }
						}
					}
				}
				.listStyle(.insetGrouped)
			}
		}
	}

	private func row(_ command: SlashCommand, scope: Bool) -> some View {
		Button {
			composer.pickFromList(command)
			dismiss()
		} label: {
			SlashCommandLabel(command: command, showsScope: scope)
				.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
				.contentShape(Rectangle())
		}
		.accessibilityIdentifier("slash-sheet-\(command.name)")
	}
}

/// The commands matching what follows the slash, above the message box, while the
/// draft is a command still being written. A tap completes the name; it never sends.
struct SlashMenuList: View {
	let composer: ComposerModel
	let draft: String

	var body: some View {
		if let hits = composer.menu(for: draft) {
			VStack(alignment: .leading, spacing: 0) {
				header(hits.count)
				ScrollView {
					LazyVStack(alignment: .leading, spacing: 0) {
						ForEach(hits, id: \.self) { command in
							row(command)
							Divider().padding(.leading, 16)
						}
					}
				}
				// About four rows: enough to choose from without pushing the screen being
				// answered off the top while the keyboard is up.
				.frame(maxHeight: 220)
				.fixedSize(horizontal: false, vertical: true)
			}
			// No fill of its own: it sits in the composer, which the terminal screen paints
			// in the grid's color, and the system background drew a band a shade darker
			// than the terminal around it. The divider and the system text styles carry the
			// edge and the contrast in either scheme.
			.overlay(alignment: .top) { Divider() }
			.accessibilityIdentifier("slash-menu")
		}
	}

	private func header(_ shown: Int) -> some View {
		HStack(spacing: 8) {
			Text(headline(shown))
				.font(.footnote)
				.foregroundStyle(composer.commandsError != nil && composer.commands == nil ? .red : .secondary)
				.frame(maxWidth: .infinity, alignment: .leading)
			if composer.commandsError != nil, composer.commands == nil, !composer.loadingCommands {
				Button("Retry") { Task { await composer.loadCommands() } }
					.font(.footnote.weight(.semibold))
					.accessibilityIdentifier("slash-menu-retry")
			}
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 6)
	}

	private func headline(_ shown: Int) -> String {
		if composer.loadingCommands, composer.commands == nil { return "Loading commands…" }
		if let error = composer.commandsError, composer.commands == nil { return error }
		let total = composer.commands?.count ?? 0
		if total == 0 { return "No commands found on this machine" }
		if shown == 0 { return "Nothing matching \"\(SlashMenuRules.query(in: draft) ?? "")\"" }
		return SlashMenuRules.count(shown: shown, of: total)
	}

	private func row(_ command: SlashCommand) -> some View {
		Button {
			composer.pick(command)
		} label: {
			SlashCommandLabel(command: command)
				.padding(.vertical, 6)
			.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
			.padding(.horizontal, 16)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.accessibilityIdentifier("slash-\(command.name)")
	}
}

/// One command, drawn the same in the sheet and the inline menu: they list the same
/// things, and two styles (a medium body name in one, a semibold callout with a scope tag
/// in the other) made them look like two features.
struct SlashCommandLabel: View {
	let command: SlashCommand
	/// Off where a section heading already says it.
	var showsScope = true

	var body: some View {
		VStack(alignment: .leading, spacing: 2) {
			HStack(alignment: .firstTextBaseline) {
				// Monospace for the name alone: it is what gets typed into the terminal.
				// `Color`, not `.primary`: inside a List button the hierarchical styles are
				// levels of the tint, which painted every row gold.
				Text("/\(command.name)")
					.font(.callout.monospaced().weight(.semibold))
					.foregroundStyle(Color.primary)
					.lineLimit(1)
				Spacer(minLength: 8)
				if showsScope, !command.scope.isEmpty {
					Text(command.scope)
						.font(.caption)
						.foregroundStyle(Color(.tertiaryLabel))
				}
			}
			if !command.description.isEmpty {
				// One line: two made the browser's rows a third of the list each.
				Text(command.description)
					.font(.footnote)
					.foregroundStyle(Color.secondary)
					.lineLimit(1)
			}
		}
	}
}
