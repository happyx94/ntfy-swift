import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Small lock around a value; Foundation's NSLock works the same on every platform.
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

/// Holds a task so a cancellation handler can cancel it, even when cancellation comes before the task exists.
final class TaskHandle: Sendable {
    private let state = Locked<(task: URLSessionTask?, cancelled: Bool)>((nil, false))

    func set(_ task: URLSessionTask) {
        let cancelled = state.withLock { s -> Bool in
            s.task = task
            return s.cancelled
        }
        if cancelled { task.cancel() }
    }

    func cancel() {
        state.withLock { s -> URLSessionTask? in
            s.cancelled = true
            return s.task
        }?.cancel()
    }
}

extension URLSession {
    /// `data(for:)` built on the completion-handler API, which every Foundation has. Cancelling the Swift task
    /// cancels the request.
    func fetch(_ request: URLRequest, taskDescription: String? = nil) async throws -> (Data, HTTPURLResponse) {
        let handle = TaskHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<(Data, HTTPURLResponse), any Error>) in
                let task = dataTask(with: request) { data, response, error in
                    if let error {
                        c.resume(throwing: error)
                    } else if let http = response as? HTTPURLResponse {
                        c.resume(returning: (data ?? Data(), http))
                    } else {
                        c.resume(throwing: NtfyError.invalidResponse("not an HTTP response"))
                    }
                }
                task.taskDescription = taskDescription
                handle.set(task)
                task.resume()
            }
        } onCancel: {
            handle.cancel()
        }
    }

    /// Upload task from a file, so the body is streamed from disk instead of held in memory.
    func upload(_ request: URLRequest, fromFile file: URL) async throws -> (Data, HTTPURLResponse) {
        let handle = TaskHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<(Data, HTTPURLResponse), any Error>) in
                let task = uploadTask(with: request, fromFile: file) { data, response, error in
                    if let error {
                        c.resume(throwing: error)
                    } else if let http = response as? HTTPURLResponse {
                        c.resume(returning: (data ?? Data(), http))
                    } else {
                        c.resume(throwing: NtfyError.invalidResponse("not an HTTP response"))
                    }
                }
                task.taskDescription = CredentialStrippingRedirectDelegate.fileUploadMarker
                handle.set(task)
                task.resume()
            }
        } onCancel: {
            handle.cancel()
        }
    }
}
