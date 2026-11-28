import Foundation
import Observation

/// The message box's two helpers: pictures attached by path, and the slash menu.
/// Owned by `TerminalModel` (one per open terminal) and editing its `draft`; no views,
/// so every rule is tested against `FakeTerminalBackend` (GuildhallTests/Composer*).
///
/// A picture cannot be pasted into a terminal, but a session reads any file whose path
/// is in the message. So it is uploaded, the server saves it, and the returned path is
/// written into the draft like any other text (`web/attach.ts`, `src/upload.ts`).
@MainActor @Observable
final class ComposerModel {
	/// A picture that could not be had at all, in words to show on its chip.
	struct Unavailable: Error {
		let message: String
		init(_ message: String) { self.message = message }
	}

	struct Attachment: Identifiable, Equatable {
		let id = UUID()
		/// A small JPEG of it, for the chip; nil until it has been read.
		var thumbnail: Data?
		var state: State
	}

	enum State: Equatable {
		/// Being read or converted on the phone.
		case preparing
		case uploading
		/// Its path is in the draft.
		case attached(String)
		/// Why it did not attach. Removable; nothing was put in the draft.
		case failed(String)
	}

	private(set) var attachments: [Attachment] = []
	/// nil until the first time the menu is opened.
	private(set) var commands: [SlashCommand]?
	private(set) var loadingCommands = false
	/// Why the list could not be had. It is asked again the next time the menu opens.
	private(set) var commandsError: String?

	/// The terminal whose draft this edits. Weak: the terminal owns this.
	@ObservationIgnored weak var terminal: TerminalModel?
	private let sessionID: String
	private let backend: any TerminalBackend
	@ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]
	/// The newest job: each waits for the one before, so pictures land in the draft in
	/// the order they were picked, as the browser's loop does (`web/attach.ts:93-101`).
	@ObservationIgnored private var lastJob: Task<Void, Never>?
	@ObservationIgnored private var menuWasOpen = false

	/// Long edge of a chip's thumbnail, in pixels: 3x its 44 pt.
	nonisolated static let thumbnailSide = 132
	/// The longest an upload may take, both tries included (see `ComposerAPI.upload`).
	/// Without one, a request on a phone changing networks never settles, and the
	/// chip would spin forever (see `deadline`).
	static let uploadDeadline: Double = 150

	init(sessionID: String, backend: any TerminalBackend) {
		self.sessionID = sessionID
		self.backend = backend
	}

	/// A picture is on its way: Send waits for it, or the message would go without its
	/// path and the picture would be lost.
	var busy: Bool {
		attachments.contains { $0.state == .preparing || $0.state == .uploading }
	}

	// MARK: Attaching

	/// Attach the picture `load` produces — from the photo picker, which may first
	/// have to fetch it from iCloud, or the clipboard. The chip shows at once.
	func attach(_ load: @escaping @Sendable () async throws -> Data?) {
		let chip = Attachment(state: .preparing)
		attachments.append(chip)
		let id = chip.id
		let before = lastJob
		let job = Task { [weak self] () -> Void in
			await self?.run(id, after: before, load: load)
		}
		jobs[id] = job
		lastJob = job
	}

	private func run(_ id: UUID, after before: Task<Void, Never>?, load: @escaping @Sendable () async throws -> Data?) async {
		defer { jobs[id] = nil }
		let prepared: (data: Data, thumbnail: Data?)
		do {
			guard let raw = try await load() else { throw ImagePrep.Failure.notAnImage }
			prepared = try await Task.detached(priority: .userInitiated) {
				let data = try ImagePrep.prepare(raw)
				return (data, ImagePrep.thumbnail(data, side: ComposerModel.thumbnailSide))
			}.value
		} catch {
			let why = (error as? Unavailable)?.message ?? (error as? ImagePrep.Failure)?.message
			return settle(id, .failed(why ?? "That picture could not be read."))
		}
		update(id) { $0.thumbnail = prepared.thumbnail }
		await before?.value
		guard !Task.isCancelled, attachments.contains(where: { $0.id == id }) else { return }
		update(id) { $0.state = .uploading }
		let backend = self.backend
		let data = prepared.data
		do {
			let path = try await deadline(Self.uploadDeadline) { try await backend.upload(image: data) }
			// Removed while it was in the air: the path is not wanted.
			guard !Task.isCancelled, attachments.contains(where: { $0.id == id }) else { return }
			if let terminal { terminal.draft = Self.insertPath(path, into: terminal.draft) }
			settle(id, .attached(path))
		} catch {
			let e = error as? TerminalError ?? .transient("Could not reach guildhall.")
			settle(id, .failed(e.message))
		}
	}

	/// Take a chip away. One still on its way is abandoned; one attached takes its path
	/// out of the draft with it.
	func remove(_ id: UUID) {
		jobs[id]?.cancel()
		jobs[id] = nil
		guard let i = attachments.firstIndex(where: { $0.id == id }) else { return }
		if case .attached(let path) = attachments[i].state, let terminal {
			terminal.draft = Self.removePath(path, from: terminal.draft)
		}
		attachments.remove(at: i)
	}

	/// Abandon every picture on its way: the terminal screen is gone (`TerminalModel`'s
	/// deinit). Canceling the job cancels its request.
	func cancelAll() {
		for job in jobs.values { job.cancel() }
		jobs = [:]
		lastJob = nil
	}

	private func update(_ id: UUID, _ change: (inout Attachment) -> Void) {
		guard let i = attachments.firstIndex(where: { $0.id == id }) else { return }
		change(&attachments[i])
	}

	private func settle(_ id: UUID, _ state: State) {
		update(id) { $0.state = state }
	}

	// MARK: The draft

	/// Called whenever the draft changes, by typing or otherwise.
	///
	/// A chip whose path is no longer in the draft goes: it was sent (the draft empties)
	/// or deleted by hand, and a chip for a picture the message no longer mentions would
	/// say something untrue. The slash list is fetched the first time it is wanted.
	func draftChanged(_ draft: String) {
		attachments.removeAll { chip in
			if case .attached(let path) = chip.state { return !draft.contains(path) }
			return false
		}
		let open = SlashMenuRules.query(in: draft) != nil
		if open, !menuWasOpen { Task { await loadCommands() } }
		menuWasOpen = open
	}

	/// The browser's text placement (`web/attach.ts:52-63`) with the caret at the end:
	/// a space before the path unless the text is empty or already ends in one, and a
	/// space after it so the next word does not run into it.
	nonisolated static func insertPath(_ path: String, into text: String) -> String {
		let lead = text.isEmpty || text.last?.isWhitespace == true ? "" : " "
		return text + lead + path + " "
	}

	/// The inverse: `path` and one space beside it, so taking a picture out leaves the
	/// text as it was typed.
	nonisolated static func removePath(_ path: String, from text: String) -> String {
		guard let range = text.range(of: path) else { return text }
		var lower = range.lowerBound
		var upper = range.upperBound
		if upper < text.endIndex, text[upper] == " " {
			upper = text.index(after: upper)
		} else if lower > text.startIndex, text[text.index(before: lower)] == " " {
			lower = text.index(before: lower)
		}
		return String(text[..<lower] + text[upper...])
	}

	// MARK: Slash commands

	/// What the menu shows for `draft`, or nil when it should be closed.
	func menu(for draft: String) -> [SlashCommand]? {
		guard let query = SlashMenuRules.query(in: draft) else { return nil }
		return SlashMenuRules.matches(commands ?? [], query: query)
	}

	/// Put `command` into the draft. It completes rather than sends: you almost always
	/// add something after a command, and a list where a mis-tap fires a command at a
	/// session is worse than one where it types six characters (`web/slashmenu.ts:9-12`).
	func pick(_ command: SlashCommand) {
		guard let terminal else { return }
		terminal.draft = SlashMenuRules.insert(command.name, into: terminal.draft)
	}

	/// `pick`, from the full list behind the slash button, which opens over any draft.
	func pickFromList(_ command: SlashCommand) {
		guard let terminal else { return }
		terminal.draft = SlashMenuRules.insertFromList(command.name, into: terminal.draft)
	}

	/// The full list for `search`, grouped by where each command comes from.
	func sections(search: String) -> [SlashMenuRules.Section] {
		SlashMenuRules.sections(commands ?? [], search: search)
	}

	/// Once per open terminal; again only after a failure, and only when the menu opens
	/// again — never on every keystroke. A refused password is not asked again at all:
	/// it is latched below this, and the screen has already stopped.
	func loadCommands() async {
		guard commands == nil, !loadingCommands, terminal?.halted != true else { return }
		loadingCommands = true
		defer { loadingCommands = false }
		let backend = self.backend
		let id = sessionID
		do {
			commands = try await deadline(TerminalModel.readDeadline) { try await backend.commands(sessionID: id) }
			commandsError = nil
		} catch {
			commandsError = (error as? TerminalError)?.message ?? "Could not reach guildhall."
		}
	}
}
