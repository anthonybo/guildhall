import SwiftUI

/// A name for a brand-new project. The server makes `~/projects/<name>`, runs `git
/// init`, and starts Claude Code there, answering the folder-trust question itself since
/// it made the folder (`createProject`, `trustNew` in `src/control.ts`).
///
/// The one thing in the sheet with no other way to do it from a phone: every other row
/// needs the folder to exist already.
struct NewProjectForm: View {
	let model: NewSessionModel
	@State private var name = ""
	@Environment(\.dismiss) private var dismiss

	private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
	private var valid: Bool { SpawnAPI.isValidProjectName(trimmed) }

	var body: some View {
		Form {
			Section {
				TextField("project name", text: $name)
					.textInputAutocapitalization(.never)
					.autocorrectionDisabled()
					.font(.body.monospaced())
					.submitLabel(.go)
					.onSubmit(create)
					.accessibilityIdentifier("new-project-name")
			} footer: {
				// The rule, said before the server has to refuse it — in red only once
				// something has been typed that breaks it.
				Text("Letters, digits, - _ or . (up to 64), starting with a letter or digit.")
					.foregroundStyle(!trimmed.isEmpty && !valid ? .red : .secondary)
			}
			if let notice = model.notice {
				Section { Text(notice).foregroundStyle(.red) }
			}
			Section {
				Button(action: create) {
					HStack {
						Text(model.sending == nil ? "Create and start" : "Creating…")
						if model.sending != nil {
							Spacer()
							ProgressView()
						}
					}
				}
				.disabled(!valid || model.sending != nil)
				.accessibilityIdentifier("new-project-create")
			}
		}
		.navigationTitle("New project")
		// Back to the sheet's root once it is waiting, where the progress is shown.
		.onChange(of: model.waiting != nil) { _, isWaiting in if isWaiting { dismiss() } }
	}

	private func create() {
		guard valid, model.sending == nil else { return }
		let name = trimmed
		Task { await model.start(.create(name: name), label: "Starting in the new \(name)") }
	}
}
