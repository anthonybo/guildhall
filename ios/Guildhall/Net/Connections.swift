import Foundation
import Observation

/// One saved computer's credentials, as a request needs them.
struct Connection: Hashable, Sendable {
	let computer: UUID
	let client: APIClient
}

/// One `GuildhallAPI` per computer, shared by every screen that talks to it.
///
/// The API is where the view session and the control-refusal latch live (API.md §0.3),
/// so sharing it per computer is what makes the latch per computer: the Control requests
/// screen polling the PC and the terminal on the Mac each have their own, and a refused
/// password on the PC stops the PC's traffic and nothing of the Mac's. Sharing it is also
/// what keeps one computer's latch whole across screens — the Mac's terminal and the
/// Mac's section of Control requests stop together, as they did with one server.
///
/// A changed address or password is a new API, so new credentials start with a clear
/// latch, exactly as a settings change always has.
@MainActor
@Observable
final class Connections {
	// Ignored: read and filled while a view body runs, and nothing on screen depends on it.
	@ObservationIgnored private var open: [UUID: (client: APIClient, api: GuildhallAPI)] = [:]
	private let make: @MainActor (Connection) -> GuildhallAPI

	init(make: @escaping @MainActor (Connection) -> GuildhallAPI) {
		self.make = make
	}

	/// The app's: sids in `keychain`, one per computer and address.
	convenience init(keychain: Keychain) {
		self.init { c in
			GuildhallAPI(client: c.client, store: KeychainSidStore(computer: c.computer, base: c.client.base, keychain: keychain))
		}
	}

	func api(_ connection: Connection) -> GuildhallAPI {
		if let held = open[connection.computer], held.client == connection.client { return held.api }
		let api = make(connection)
		open[connection.computer] = (connection.client, api)
		return api
	}

	/// A removed computer: nothing more is sent with its credentials from here.
	func forget(_ computer: UUID) {
		open[computer] = nil
	}
}
