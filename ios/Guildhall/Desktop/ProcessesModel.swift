import Observation
import SwiftUI

/// The process list's state (B-34 on the phone): a computer's programs, refreshed every
/// 3 s while the sheet is up and the app is in front, and ending one that is stuck.
@MainActor
@Observable
final class ProcessesModel {
	var showing = false
	private(set) var list: [DesktopAPI.Process] = []
	private(set) var loaded = false
	private(set) var note: String?
	/// What the last End did, in words: "Ended …" or why not.
	var outcome: String?
	private(set) var halted = false
	/// The pid being ended, so its row can show it.
	private(set) var ending: Int?

	@ObservationIgnored private var api: GuildhallAPI?
	@ObservationIgnored private var loop: Task<Void, Never>?
	@ObservationIgnored private var active = true

	static let every: Duration = .seconds(3)

	/// Busiest first, then biggest, filtered by name or window title.
	nonisolated static func shown(_ list: [DesktopAPI.Process], matching query: String) -> [DesktopAPI.Process] {
		let q = query.trimmingCharacters(in: .whitespaces).lowercased()
		return list
			.filter { q.isEmpty || $0.name.lowercased().contains(q) || ($0.title ?? "").lowercased().contains(q) }
			.sorted { ($0.cpu ?? -1, $0.mb) > ($1.cpu ?? -1, $1.mb) }
	}

	func show(_ api: GuildhallAPI) {
		if self.api !== api {
			self.api = api
			list = []
			loaded = false
			note = nil
		}
		showing = true
	}

	/// The sheet appeared or went away; the app came to the front or left it.
	func setVisible(_ visible: Bool) {
		visible ? start() : stop()
	}

	func setActive(_ now: Bool) {
		active = now
		if showing { now ? start() : stop() }
	}

	func retry() async {
		await api?.retry()
		halted = false
		note = nil
		start()
	}

	func end(_ p: DesktopAPI.Process) async {
		guard let api else { return }
		ending = p.pid
		defer { ending = nil }
		do {
			try await DesktopAPI(api).end(pid: p.pid, name: p.name)
			outcome = "Ended \(p.name)."
			list.removeAll { $0.pid == p.pid }
		} catch {
			outcome = "Could not end \(p.name): \(DesktopAPI.reason(error))"
			if DesktopAPI.needsPerson(error) { halted = true }
		}
	}

	private func start() {
		guard showing, active, !halted, loop == nil, let api else { return }
		loop = Task { [weak self] in await self?.run(DesktopAPI(api)) }
	}

	private func stop() {
		loop?.cancel()
		loop = nil
	}

	private func run(_ desktop: DesktopAPI) async {
		while !Task.isCancelled, showing, active, !halted {
			do {
				list = try await desktop.processes()
				loaded = true
				note = nil
			} catch is CancellationError {
				break
			} catch {
				note = DesktopAPI.reason(error)
				if DesktopAPI.needsPerson(error) {
					halted = true
					break
				}
			}
			try? await Task.sleep(for: Self.every)
		}
		loop = nil
	}
}
