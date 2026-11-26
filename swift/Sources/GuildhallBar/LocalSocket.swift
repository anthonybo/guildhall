import Darwin
import Foundation

/// Reads the room from a guildhall that is already running, over its private socket.
///
/// The other end is `src/serve/local.ts`: connect, and it writes one snapshot and closes.
/// This replaces starting `node dist/main.mjs --sessions` on every poll, which measured at
/// ~0.38 cpu-s a run — 7-8% of a core, all day, at one poll every 5 seconds — while the
/// guildhall that answers here has the room warm at a few cpu-ms.
///
/// `nil` means nobody answered usefully, and the caller falls back to spawning. That is
/// the normal case when no guildhall is running, so nothing here is an error worth showing.
enum LocalSocket {
	/// Beside config.json, resolved the same way `Settings.load` resolves the directory.
	static var path: String {
		let dir = ProcessInfo.processInfo.environment["GUILDHALL_CONFIG_DIR"]
			?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/guildhall").path
		return dir + "/room.sock"
	}

	/// Off the caller's thread: these are blocking calls, and the actor that polls must not
	/// sit on one.
	static func read(_ path: String = path) async -> Data? {
		await withCheckedContinuation { done in
			DispatchQueue.global(qos: .utility).async { done.resume(returning: readNow(path)) }
		}
	}

	private static func readNow(_ path: String) -> Data? {
		let fd = socket(AF_UNIX, SOCK_STREAM, 0)
		guard fd >= 0 else { return nil }
		defer { close(fd) }
		// A guildhall that accepted and then hung must cost one slow poll, not a frozen icon.
		var limit = timeval(tv_sec: 2, tv_usec: 0)
		setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
		var one: Int32 = 1
		setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

		var addr = sockaddr_un()
		addr.sun_family = sa_family_t(AF_UNIX)
		let bytes = Array(path.utf8)
		let room = MemoryLayout.size(ofValue: addr.sun_path)
		guard bytes.count < room else { return nil }
		withUnsafeMutableBytes(of: &addr.sun_path) { dst in
			dst.copyBytes(from: bytes)
			dst[bytes.count] = 0
		}
		let ok = withUnsafePointer(to: &addr) {
			$0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
				connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
			}
		}
		guard ok == 0 else { return nil }

		var out = Data()
		var buf = [UInt8](repeating: 0, count: 64 * 1024)
		while true {
			let n = recv(fd, &buf, buf.count, 0)
			if n > 0 { out.append(buf, count: n); continue }
			// 0 is the server closing — the whole answer. Below 0 is a timeout or a reset,
			// and a half-read snapshot is no snapshot.
			return n == 0 && !out.isEmpty ? out : nil
		}
	}
}
