import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Settings for ``NtfyClient/subscribe(topics:since:filter:options:)``.
public struct SubscribeOptions: Sendable, Equatable {
    /// Reconnect after the connection drops or the server closes it. Errors that won't go away by retrying (bad
    /// credentials, a forbidden or invalid topic) still end the stream.
    public var reconnect: Bool
    /// First wait before reconnecting; it doubles after each failed attempt, with jitter.
    public var initialDelay: TimeInterval
    /// Longest wait between reconnects.
    public var maxDelay: TimeInterval
    /// Give up on a connection that sends nothing for this long. ntfy sends a keepalive every 45 seconds by default,
    /// so keep this above your server's keepalive interval.
    public var idleTimeout: TimeInterval
    /// Also yield `keepalive` events.
    public var includeKeepalives: Bool
    /// How many events the stream holds while the consumer is busy. See ``Buffering``.
    public var buffering: Buffering

    /// What the stream does with events that arrive faster than the consumer reads them. Every yielded event takes
    /// a slot, including `open`, `message_delete` and `message_clear`, so those can be dropped too. Sizes below 1
    /// count as 1.
    public enum Buffering: Sendable, Equatable {
        /// Keep every event. Memory grows if the consumer stalls.
        case unbounded
        /// Keep only the newest `n` events and drop older ones.
        case newest(Int)
        /// Keep the oldest `n` events and drop new ones until there is room.
        case oldest(Int)
    }

    /// Delays are capped at one day.
    ///
    /// Events dropped by a bounded ``buffering`` are gone for good: the stream already counts them as seen, so a
    /// reconnect won't fetch them again. Use ``NtfyClient/poll(topics:since:scheduled:filter:)`` to catch up if that matters.
    public init(
        reconnect: Bool = true, initialDelay: TimeInterval = 1, maxDelay: TimeInterval = 60,
        idleTimeout: TimeInterval = 90, includeKeepalives: Bool = false, buffering: Buffering = .unbounded
    ) {
        self.reconnect = reconnect
        self.initialDelay = initialDelay
        self.maxDelay = maxDelay
        self.idleTimeout = idleTimeout
        self.includeKeepalives = includeKeepalives
        self.buffering = buffering
    }

    var bufferingPolicy: AsyncThrowingStream<Event, Error>.Continuation.BufferingPolicy {
        switch buffering {
        case .unbounded: return .unbounded
        case .newest(let n): return .bufferingNewest(max(1, n))
        case .oldest(let n): return .bufferingOldest(max(1, n))
        }
    }
}

extension NtfyClient {
    /// Live events from one or more topics over ntfy's JSON stream.
    ///
    /// The stream yields an `open` event for each connection, then `message`, `message_delete` and
    /// `message_clear` events as they arrive. After a drop it reconnects with `since=` set to the last message id
    /// it saw (or the time of the first `open`), so nothing the server still has is missed, and it skips ids it
    /// already yielded. Stop by cancelling the consuming task or breaking out of the loop.
    ///
    /// ```swift
    /// for try await e in ntfy.subscribe(topics: ["alerts", "backups"]) where e.isMessage {
    ///     print(e.topic, e.message ?? "")
    /// }
    /// ```
    public func subscribe(
        topics: [String], since: Since? = nil, filter: Filter = Filter(), options: SubscribeOptions = SubscribeOptions()
    ) -> AsyncThrowingStream<Event, Error> {
        subscribe(topics: topics, since: since, filter: filter, options: options, onFinish: nil)
    }

    /// `onFinish` runs right before the stream finishes, after every event was handed to it. Tests use it.
    func subscribe(
        topics: [String], since: Since?, filter: Filter, options: SubscribeOptions,
        onFinish: (@Sendable () -> Void)?
    ) -> AsyncThrowingStream<Event, Error> {
        let (stream, continuation) = AsyncThrowingStream<Event, Error>.makeStream(
            bufferingPolicy: options.bufferingPolicy)
        let task = Task {
            await self.runSubscription(topics: topics, since: since, filter: filter, options: options, continuation)
            onFinish?()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Like ``subscribe(topics:since:filter:options:)`` for one topic.
    public func subscribe(topic: String, since: Since? = nil) -> AsyncThrowingStream<Event, Error> {
        subscribe(topics: [topic], since: since)
    }

    private func runSubscription(
        topics: [String], since: Since?, filter: Filter, options: SubscribeOptions,
        _ out: AsyncThrowingStream<Event, Error>.Continuation
    ) async {
        do {
            _ = try subscribeQuery(topics: topics, since: since, filter: filter)
        } catch {
            out.finish(throwing: error)
            return
        }
        // Pin a relative start to a fixed time, so a reconnect before the first message doesn't move the window.
        var start = since
        if case .duration(let secs) = since { start = .date(Date().addingTimeInterval(-max(0, secs))) }
        let state = Locked(SubscriptionState(cursor: start))
        var failures = 0
        while !Task.isCancelled {
            state.withLock { $0.messagesThisConnection = 0 }
            let connectedAt = Date()
            var failure: Error?
            do {
                let query = try subscribeQuery(topics: topics, since: state.withLock { $0.cursor }, filter: filter)
                try await streamOnce(
                    request("GET", [topics.joined(separator: ","), "json"], query: query), options: options
                ) { event in
                    if let e = state.withLock({ $0.accept(event, includeKeepalives: options.includeKeepalives) }) {
                        out.yield(e)
                    }
                }
            } catch {
                failure = error
            }
            if Task.isCancelled { break }
            if let ntfy = failure as? NtfyError, ntfy.status != nil, !ntfy.isTransient {
                out.finish(throwing: ntfy)
                return
            }
            if let ntfy = failure as? NtfyError, case .invalidResponse = ntfy {
                // Not an ntfy stream (a captive portal or a misrouted proxy, say); retrying won't help.
                out.finish(throwing: ntfy)
                return
            }
            if let url = failure as? URLError, Self.fatalURLErrors.contains(url.code) {
                // TLS, ATS or URL problems that a retry won't fix.
                out.finish(throwing: url)
                return
            }
            guard options.reconnect else {
                if let failure { out.finish(throwing: failure) } else { out.finish() }
                return
            }
            // Back off from scratch only after a connection that was actually useful, so a proxy that accepts and
            // then closes right away doesn't get hammered.
            if state.withLock({ $0.messagesThisConnection > 0 }) || Date().timeIntervalSince(connectedAt) > 30 {
                failures = 0
            }
            let base = min(options.maxDelay, options.initialDelay * pow(2, Double(min(failures, 30))))
            let delay = min(86400, max(0, base * Double.random(in: 0.5...1.0)))
            failures += 1
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                break
            }
        }
        out.finish()
    }

    static let fatalURLErrors: Set<URLError.Code> = [
        .badURL, .unsupportedURL, .appTransportSecurityRequiresSecureConnection, .serverCertificateUntrusted,
        .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
        .secureConnectionFailed, .clientCertificateRejected, .clientCertificateRequired, .userAuthenticationRequired,
    ]

    /// One HTTP connection: calls `onEvent` for every event line until the server closes the stream. Throws for
    /// a non-2xx answer, a broken line or a network error.
    private func streamOnce(
        _ request: URLRequest, options: SubscribeOptions, onEvent: @escaping @Sendable (Event) -> Void
    ) async throws {
        var req = request
        req.timeoutInterval = options.idleTimeout
        let config = session.configuration.copy() as! URLSessionConfiguration
        config.timeoutIntervalForRequest = options.idleTimeout
        config.timeoutIntervalForResource = 7 * 24 * 3600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = StreamDelegate(sensitiveHeaders: Array(headers.keys), onEvent: onEvent)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let streamSession = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
        defer { streamSession.invalidateAndCancel() }
        let handle = TaskHandle()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                delegate.setContinuation(c)
                let task = streamSession.dataTask(with: req)
                handle.set(task)
                task.resume()
            }
        } onCancel: {
            handle.cancel()
        }
    }
}

struct SubscriptionState {
    var cursor: Since?
    var recent: [String] = []
    var messagesThisConnection = 0

    /// Updates the resume point and drops duplicates. Returns the event to yield, or nil.
    mutating func accept(_ e: Event, includeKeepalives: Bool) -> Event? {
        switch e.event {
        case .keepalive:
            return includeKeepalives ? e : nil
        case .open:
            // Resume from the first connection's start, so a drop before any message loses nothing.
            if cursor == nil { cursor = .date(e.time) }
            return e
        case .message, .messageDelete, .messageClear:
            if recent.contains(e.id) { return nil }
            recent.append(e.id)
            if recent.count > 500 { recent.removeFirst(recent.count - 500) }
            // Messages sent with cache off aren't in the server's cache, so the server can't resume from their id.
            cursor = e.expires == nil ? .date(e.time) : .id(e.id)
            messagesThisConnection += 1
            return e
        default:
            return e
        }
    }
}

/// Streaming delegate for one subscription connection. Splits the body into lines as it arrives.
final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let redirects: CredentialStrippingRedirectDelegate
    private let onEvent: @Sendable (Event) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var buffer = Data()
    private var errorBody = Data()
    private var failure: Error?

    init(sensitiveHeaders: [String], onEvent: @escaping @Sendable (Event) -> Void) {
        redirects = CredentialStrippingRedirectDelegate(sensitiveHeaders: sensitiveHeaders)
        self.onEvent = onEvent
    }

    func setContinuation(_ c: CheckedContinuation<Void, Error>) {
        lock.lock()
        continuation = c
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        redirects.urlSession(
            session, task: task, willPerformHTTPRedirection: response, newRequest: request,
            completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let status = (dataTask.response as? HTTPURLResponse)?.statusCode ?? 0
        var events: [Event] = []
        lock.lock()
        if failure != nil {
            lock.unlock()
            return
        }
        if !(200..<300).contains(status) {
            if errorBody.count < 65536 { errorBody.append(data.prefix(65536 - errorBody.count)) }
            lock.unlock()
            return
        }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            do {
                if let e = try Self.parse(line) { events.append(e) }
            } catch {
                failure = error
                break
            }
        }
        // A single line far beyond ntfy's limits means this isn't an ntfy stream.
        if failure == nil && buffer.count > 4 * 1024 * 1024 {
            failure = NtfyError.invalidResponse("line too long in JSON stream")
        }
        let failed = failure != nil
        lock.unlock()
        for e in events { onEvent(e) }
        if failed { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        var last: Event?
        lock.lock()
        var result: Error? = failure
        if result == nil, task.response != nil, !(200..<300).contains(status) {
            result = NtfyError.from(status: status, body: errorBody)
        }
        if result == nil, let error { result = error }
        if result == nil, !buffer.isEmpty {
            do { last = try Self.parse(buffer[...]) } catch { result = error }
            buffer.removeAll()
        }
        let c = continuation
        continuation = nil
        lock.unlock()
        if let last { onEvent(last) }
        if let result { c?.resume(throwing: result) } else { c?.resume() }
    }

    static func parse(_ line: Data.SubSequence) throws -> Event? {
        let trimmed = line.filter { $0 != 0x0D }
        if trimmed.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) { return nil }
        do {
            return try JSONDecoder().decode(Event.self, from: Data(trimmed))
        } catch {
            throw NtfyError.invalidResponse("bad line in JSON stream")
        }
    }
}
