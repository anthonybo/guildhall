import Foundation

/// One long answer, read in the chunks it arrives in. `URLSession.bytes` hands out one byte
/// at a time, which is fine for an event feed and not for megabytes of pictures a second.
struct ByteStream: Sendable {
	let response: HTTPURLResponse
	/// Ends when the server ends the answer; throws when the line is lost.
	let chunks: AsyncThrowingStream<Data, Error>
	private let task: URLSessionTask

	func cancel() { task.cancel() }

	/// Resolves once the answer's headers are here.
	static func open(_ request: URLRequest, on session: URLSession) async throws -> ByteStream {
		let (chunks, feed) = AsyncThrowingStream<Data, Error>.makeStream()
		let reader = Reader(feed)
		let task = session.dataTask(with: request)
		task.delegate = reader
		feed.onTermination = { _ in task.cancel() }
		let response = try await withTaskCancellationHandler {
			try await withCheckedThrowingContinuation { waiting in
				reader.expect(waiting)
				task.resume()
			}
		} onCancel: {
			task.cancel()
		}
		return ByteStream(response: response, chunks: chunks, task: task)
	}

	private final class Reader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
		private let feed: AsyncThrowingStream<Data, Error>.Continuation
		private let lock = NSLock()
		private var waiting: CheckedContinuation<HTTPURLResponse, Error>?

		init(_ feed: AsyncThrowingStream<Data, Error>.Continuation) { self.feed = feed }

		func expect(_ w: CheckedContinuation<HTTPURLResponse, Error>) { lock.withLock { waiting = w } }

		private func answer(_ result: Result<HTTPURLResponse, Error>) {
			let w = lock.withLock { () -> CheckedContinuation<HTTPURLResponse, Error>? in
				defer { waiting = nil }
				return waiting
			}
			w?.resume(with: result)
		}

		func urlSession(
			_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
			completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
		) {
			if let http = response as? HTTPURLResponse { answer(.success(http)) } else { answer(.failure(URLError(.badServerResponse))) }
			completionHandler(.allow)
		}

		func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { feed.yield(data) }

		func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
			answer(.failure(error ?? URLError(.badServerResponse)))
			feed.finish(throwing: error)
		}

		/// Never followed, as everywhere (`GuildhallAPI.makeSession`).
		func urlSession(
			_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
			newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
		) { completionHandler(nil) }
	}
}
