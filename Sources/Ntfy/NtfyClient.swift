import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Client for one ntfy server, self-hosted or ntfy.sh.
///
/// ```swift
/// let ntfy = try NtfyClient(baseURL: URL(string: "https://ntfy.example.com")!, auth: .token("tk_..."))
/// try await ntfy.publish(Message(topic: "backups", message: "Nightly backup done", tags: ["white_check_mark"]))
///
/// for try await event in ntfy.subscribe(topics: ["backups"]) where event.isMessage {
///     print(event.title ?? "", event.message ?? "")
/// }
/// ```
///
/// The client is `Sendable`, every call is `async`, and cancelling the calling task cancels the request.
public final class NtfyClient: Sendable {
    /// How to log in to a protected topic.
    public enum Auth: Sendable, Equatable {
        case none
        /// Access token, sent as `Authorization: Bearer <token>`.
        case token(String)
        /// User name and password, sent as HTTP Basic auth. Use HTTPS: Basic auth is only base64.
        case basic(username: String, password: String)

        var header: String? {
            switch self {
            case .none: return nil
            case .token(let t): return "Bearer " + t
            case .basic(let u, let p): return "Basic " + Data("\(u):\(p)".utf8).base64EncodedString()
            }
        }
    }

    /// How ``publish(_:mode:)`` sends a message.
    public enum PublishMode: Sendable {
        /// One JSON object POSTed to the server root. Handles any text, so it's the default.
        case json
        /// Body is the message text, parameters go in `X-*` headers, POSTed to the topic URL. Non-ASCII header values
        /// are sent RFC 2047 encoded. Useful behind proxies that only allow topic URLs.
        case headers
    }

    /// Server root, for example `https://ntfy.sh` or `https://example.com/ntfy` behind a reverse proxy.
    public let baseURL: URL
    public let auth: Auth
    /// Extra headers sent with every request, for example a proxy's access header.
    public let headers: [String: String]
    public let session: URLSession
    private let ownsSession: Bool

    /// - Parameters:
    ///   - baseURL: server root; `http` or `https`, without a query or fragment.
    ///   - auth: credentials for protected topics.
    ///   - headers: extra headers for every request. They count as credentials and are dropped on cross-origin
    ///     redirects.
    ///   - session: session for publish and poll. By default the client makes its own with a
    ///     ``CredentialStrippingRedirectDelegate``. A session you pass is used as is. ``subscribe(topics:since:filter:options:)``
    ///     always opens its own session (with your session's configuration) because it needs a streaming delegate.
    /// - Throws: ``NtfyError/invalidBaseURL(_:)``.
    public init(
        baseURL: URL = URL(string: "https://ntfy.sh")!, auth: Auth = .none, headers: [String: String] = [:],
        session: URLSession? = nil
    ) throws {
        let c = URLComponents(url: baseURL, resolvingAgainstBaseURL: true)
        guard ["http", "https"].contains(c?.scheme?.lowercased() ?? ""), c?.host?.isEmpty == false else {
            throw NtfyError.invalidBaseURL("\(baseURL.absoluteString) is not an http or https URL")
        }
        guard c?.query == nil, c?.fragment == nil else {
            throw NtfyError.invalidBaseURL("\(baseURL.absoluteString) must not have a query or fragment")
        }
        self.baseURL = baseURL
        self.auth = auth
        self.headers = headers
        if let session {
            self.session = session
            ownsSession = false
        } else {
            self.session = URLSession(
                configuration: .ephemeral, delegate: CredentialStrippingRedirectDelegate(sensitiveHeaders: Array(headers.keys)),
                delegateQueue: nil)
            ownsSession = true
        }
    }

    deinit {
        if ownsSession { session.finishTasksAndInvalidate() }
    }

    // MARK: Publishing

    /// Publish a message and return it as the server stored it (with its `id`, `time` and `expires`).
    @discardableResult
    public func publish(_ message: Message, mode: PublishMode = .json) async throws -> Event {
        try checkName(message.topic)
        if let s = message.sequenceID { try checkName(s) }
        var req: URLRequest
        switch mode {
        case .json:
            req = request("POST", [], body: try message.jsonBody())
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case .headers:
            req = request("POST", [message.topic], body: Data((message.message ?? "").utf8))
            for (k, v) in try message.headerFields() { req.setValue(headerValue(v), forHTTPHeaderField: k) }
        }
        return try await event(from: send(req))
    }

    /// Publish text to a topic.
    @discardableResult
    public func publish(topic: String, _ text: String) async throws -> Event {
        try await publish(Message(topic: topic, message: text))
    }

    /// Upload `data` as the message's attachment. The text goes in `X-Message`; `filename` (or `message.filename`)
    /// is the name shown in the app. The server must have attachments enabled.
    @discardableResult
    public func publish(_ message: Message, attachment data: Data, filename: String? = nil) async throws -> Event {
        try checkName(message.topic)
        if let s = message.sequenceID { try checkName(s) }
        if message.attach != nil {
            throw NtfyError.invalidMessage("a message can't have both an uploaded attachment and an attach URL")
        }
        var m = message
        if let filename { m.filename = filename }
        var req = request("PUT", [m.topic], body: data)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if let text = m.message { req.setValue(headerValue(text), forHTTPHeaderField: "X-Message") }
        for (k, v) in try m.headerFields() { req.setValue(headerValue(v), forHTTPHeaderField: k) }
        return try await event(from: send(req))
    }

    /// Mark the notifications in a sequence as read and dismiss them (`message_clear`).
    public func clear(topic: String, sequenceID: String) async throws {
        try checkName(topic)
        try checkName(sequenceID)
        _ = try await send(request("PUT", [topic, sequenceID, "clear"]))
    }

    /// Delete the notifications in a sequence from the clients (`message_delete`).
    public func delete(topic: String, sequenceID: String) async throws {
        try checkName(topic)
        try checkName(sequenceID)
        _ = try await send(request("DELETE", [topic, sequenceID]))
    }

    // MARK: Reading

    /// Cached messages on one or more topics, then return. Without `since` the server sends its whole cache for the
    /// topics; pass the last id you saw to get only newer ones.
    ///
    /// - Parameter scheduled: also return messages whose delayed delivery hasn't happened yet.
    public func poll(
        topics: [String], since: Since? = nil, scheduled: Bool = false, filter: Filter = Filter()
    ) async throws -> [Event] {
        var q = try subscribeQuery(topics: topics, since: since, filter: filter)
        q.insert(URLQueryItem(name: "poll", value: "1"), at: 0)
        if scheduled { q.append(URLQueryItem(name: "scheduled", value: "1")) }
        let data = try await send(request("GET", [topics.joined(separator: ","), "json"], query: q))
        return try Self.events(in: data).filter { $0.event != .keepalive && $0.event != .open }
    }

    /// Like ``poll(topics:since:scheduled:filter:)`` for one topic.
    public func poll(topic: String, since: Since? = nil) async throws -> [Event] {
        try await poll(topics: [topic], since: since)
    }

    // MARK: Plumbing

    func subscribeQuery(topics: [String], since: Since?, filter: Filter) throws -> [URLQueryItem] {
        guard !topics.isEmpty else { throw NtfyError.invalidTopic("") }
        for t in topics { try checkName(t) }
        var q: [URLQueryItem] = []
        if let since { q.append(URLQueryItem(name: "since", value: since.value)) }
        q += filter.queryItems
        return q
    }

    func url(_ components: [String], query: [URLQueryItem] = []) -> URL {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: true)!
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        // Components are validated topic names, ids or fixed words, so they need no escaping.
        c.percentEncodedPath = path + "/" + components.joined(separator: "/")
        if query.isEmpty {
            c.percentEncodedQuery = nil
        } else {
            // Encode '+', '&' and '=' too: Go reads '+' in a query as a space.
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "+&=")
            c.percentEncodedQuery = query.map { item in
                let v = (item.value ?? "").addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
                return item.name + "=" + v
            }.joined(separator: "&")
        }
        return c.url!
    }

    func request(_ method: String, _ components: [String], query: [URLQueryItem] = [], body: Data? = nil) -> URLRequest {
        var r = URLRequest(url: url(components, query: query))
        r.httpMethod = method
        r.httpBody = body
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let a = auth.header { r.setValue(a, forHTTPHeaderField: "Authorization") }
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        return r
    }

    func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.fetch(request)
        guard (200..<300).contains(response.statusCode) else {
            throw NtfyError.from(status: response.statusCode, body: data)
        }
        return data
    }

    func event(from data: Data) throws -> Event {
        do {
            return try JSONDecoder().decode(Event.self, from: data)
        } catch {
            throw NtfyError.invalidResponse("expected a message object, got \(data.count) bytes")
        }
    }

    /// Parses newline-delimited JSON. Blank lines are skipped; a line that isn't an event throws.
    static func events(in data: Data) throws -> [Event] {
        try data.split(separator: 0x0A).compactMap { line in
            let trimmed = line.drop(while: { $0 == 0x20 || $0 == 0x0D || $0 == 0x09 })
            if trimmed.isEmpty || trimmed.allSatisfy({ $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }) { return nil }
            do {
                return try JSONDecoder().decode(Event.self, from: Data(trimmed))
            } catch {
                throw NtfyError.invalidResponse("bad line in JSON stream")
            }
        }
    }
}

/// Where a poll or subscription starts reading the server's cache.
public enum Since: Sendable, Equatable {
    /// Everything the server still has.
    case all
    /// Only the newest cached message.
    case latest
    /// Messages after this message id.
    case id(String)
    /// Messages since this time (second precision).
    case date(Date)
    /// Messages from the last `seconds`.
    case duration(TimeInterval)

    var value: String {
        switch self {
        case .all: return "all"
        case .latest: return "latest"
        case .id(let id): return id
        case .date(let d): return String(Int64(d.timeIntervalSince1970.rounded(.down)))
        case .duration(let s): return "\(Int64(max(0, s).rounded(.up)))s"
        }
    }
}

/// Server-side filters for poll and subscribe. Priorities match any; tags must all match.
public struct Filter: Sendable, Equatable {
    public var id: String?
    public var message: String?
    public var title: String?
    public var priorities: [Priority]
    public var tags: [String]

    public init(id: String? = nil, message: String? = nil, title: String? = nil, priorities: [Priority] = [], tags: [String] = []) {
        self.id = id
        self.message = message
        self.title = title
        self.priorities = priorities
        self.tags = tags
    }

    var queryItems: [URLQueryItem] {
        var q: [URLQueryItem] = []
        if let id { q.append(URLQueryItem(name: "id", value: id)) }
        if let message { q.append(URLQueryItem(name: "message", value: message)) }
        if let title { q.append(URLQueryItem(name: "title", value: title)) }
        if !priorities.isEmpty {
            q.append(URLQueryItem(name: "priority", value: priorities.map { String($0.rawValue) }.joined(separator: ",")))
        }
        if !tags.isEmpty { q.append(URLQueryItem(name: "tags", value: tags.joined(separator: ","))) }
        return q
    }
}
