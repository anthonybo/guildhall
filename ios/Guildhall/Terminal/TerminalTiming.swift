import Foundation

/// The wait after `failures` failed reads in a row: 2, 4, 8, 16, then 30 s.
///
/// Shared by the terminal and the history. Both used to poll at their healthy rate
/// whatever happened; on a phone that is a radio kept awake for nothing while the Mac
/// is unreachable. 30 s is the browser's own ceiling for reconnecting the event
/// stream (API.md §2).
func failureBackoff(_ failures: Int) -> Duration {
	.seconds(min(30, 2 << min(max(failures, 1) - 1, 4)))
}

/// Run `op`, or throw a transient "did not answer in time" after `seconds`.
///
/// Here rather than trusting the backend's own timeout: the 35 s for a send is a
/// rule of this screen (API.md §5), and a request with no deadline never settles on a
/// phone changing networks — which left the browser's Send button disabled forever.
func deadline<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
	try await withThrowingTaskGroup(of: T.self) { group in
		group.addTask { try await op() }
		group.addTask {
			try await Task.sleep(for: .seconds(seconds))
			throw TerminalError.transient("The Mac did not answer in time.")
		}
		defer { group.cancelAll() }
		guard let first = try await group.next() else { throw CancellationError() }
		return first
	}
}
