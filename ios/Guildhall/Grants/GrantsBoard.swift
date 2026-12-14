import Foundation
import Observation

/// Control requests on every saved computer: one `GrantsModel` per computer, each over
/// that computer's own `GuildhallAPI`, so each keeps its own poll, its own backoff and
/// its own refusal latch. A wrong control password on the PC stops the PC's section
/// and nothing else.
///
/// Every action goes through the section it was pressed in, so an approval can only
/// reach the computer whose list showed the request — the id and the code both came
/// from that computer's `/api/grants`.
@MainActor @Observable
final class GrantsBoard {
	struct Section: Identifiable {
		let computer: Computer
		/// Where it is reached, for the header: two computers can share a name.
		let address: String
		let model: GrantsModel
		var id: UUID { computer.id }
	}

	let sections: [Section]
	/// Every saved computer, including those without the codes to be asked.
	let saved: [Computer]
	/// The computer a link asked for (`guildhall://grants?computer=`), or nil for all.
	let focus: HostPort?
	/// Whether the person chose to see every computer after arriving from a link.
	var showingAll = false

	init(sections: [Section], saved: [Computer]? = nil, focus: HostPort? = nil) {
		self.sections = sections
		self.saved = saved ?? sections.map(\.computer)
		self.focus = focus
	}

	/// The app's: every computer `settings` can ask, each on its shared API.
	convenience init(settings: SettingsStore, connections: Connections, focus: HostPort?) {
		let sections = settings.grantConnections.map { computer, link in
			Section(computer: computer, address: link.client.base.absoluteString,
			        model: GrantsModel(api: GrantsAPI(connections.api(link))))
		}
		self.init(sections: sections, saved: settings.computers, focus: focus)
	}

	/// The section the link named, matched against the sections' own computers.
	var focused: Section? {
		guard let focus, let computer = focus.match(in: sections.map(\.computer)) else { return nil }
		return sections.first { $0.id == computer.id }
	}

	/// What the screen lists: the linked computer alone until the person asks for all.
	var shown: [Section] {
		guard focus != nil, !showingAll else { return sections }
		return focused.map { [$0] } ?? []
	}

	/// The link's computer is saved but cannot be asked yet: no passcode or control
	/// password. Its form is where to go.
	var incompleteFocus: Computer? {
		guard let focus, focused == nil else { return nil }
		return focus.match(in: saved)
	}

	/// A link named a computer that is not saved here at all: offer to add it.
	var unknownFocus: HostPort? {
		guard let focus, focused == nil, incompleteFocus == nil else { return nil }
		return focus
	}

	/// Only what is shown is polled: a link to the PC does not read the Mac every 5 s.
	func setVisible(_ visible: Bool) {
		let shown = Set(self.shown.map(\.id))
		for s in sections { s.model.setVisible(visible && shown.contains(s.id)) }
	}

	func setActive(_ active: Bool) {
		for s in sections { s.model.setActive(active) }
	}

	/// After "Show every computer": start the ones that were not shown.
	func showAll(visible: Bool) {
		showingAll = true
		setVisible(visible)
	}

	var pendingCount: Int { shown.reduce(0) { $0 + $1.model.list.pending.count } }
}
