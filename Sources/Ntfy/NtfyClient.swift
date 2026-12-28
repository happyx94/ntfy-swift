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
    public enum Auth: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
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

        // Keep secrets out of print(), dump() and debugger output.
        public var description: String {
            switch self {
            case .none: return "none"
            case .token: return "token(<redacted>)"
            case .basic(let u, _): return "basic(username: \(u), password: <redacted>)"
            }
        }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .enum) }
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
    /// The session used for publish and poll. A session the client made itself is invalidated when the client is
    /// released, so don't keep using it after that.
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
    /// - Throws: ``NtfyError/invalidBaseURL(_:)`` for a bad URL (including one with a user or password in it; use
    ///   `.basic` instead), ``NtfyError/invalidHeader(_:)`` for a credential or header with a line break or NUL in it.
    public init(
        baseURL: URL = URL(string: "https://ntfy.sh")!, auth: Auth = .none, headers: [String: String] = [:],
        session: URLSession? = nil
    ) throws {
        // Errors here never repeat the URL, since it may hold a password or an auth token.
        let c = URLComponents(url: baseURL, resolvingAgainstBaseURL: true)
        guard ["http", "https"].contains(c?.scheme?.lowercased() ?? ""), c?.host?.isEmpty == false else {
            throw NtfyError.invalidBaseURL("not an http or https URL")
        }
        guard c?.user == nil, c?.password == nil else {
            throw NtfyError.invalidBaseURL("the URL must not contain a user or password; use auth: .basic")
        }
        guard c?.query == nil, c?.fragment == nil else {
            throw NtfyError.invalidBaseURL("the URL must not have a query or fragment")
        }
        func clean(_ v: String) -> Bool { !v.unicodeScalars.contains { $0 == "\r" || $0 == "\n" || $0 == "\0" } }
        switch auth {
        case .none: break
        case .token(let t):
            guard clean(t), !t.isEmpty else { throw NtfyError.invalidHeader("Authorization") }
        case .basic(let u, let p):
            guard clean(u), clean(p), !u.contains(":") else { throw NtfyError.invalidHeader("Authorization") }
        }
        for (k, v) in headers where !clean(k) || !clean(v) || k.isEmpty || k.contains(":") {
            throw NtfyError.invalidHeader(clean(k) ? k : "header name")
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
        if message.filename != nil && message.attach == nil {
            // The server would turn the message text into a file.
            throw NtfyError.invalidMessage("filename needs an attach URL; to upload a file use publish(_:attachment:filename:)")
        }
        var req: URLRequest
        switch mode {
        case .json:
            req = request("POST", [], body: try message.jsonBody())
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        case .headers:
            req = request("POST", [message.topic], body: Data((message.message ?? "").utf8))
            req.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
            for (k, v) in try message.headerFields() { req.setValue(headerValue(v), forHTTPHeaderField: k) }
        }
        return try await event(from: send(req))
    }

    /// Publish text to a topic.
    @discardableResult
    public func publish(topic: String, _ text: String) async throws -> Event {
        try await publish(Message(topic: topic, message: text))
    }

    /// Upload `data` as the message's attachment. The text goes in `X-Message`; `filename` (or `message.filename`,
    /// else "attachment") is the name shown in the app. The server must have attachments enabled.
    ///
    /// The text travels in a header, so keep it short (proxies often cap headers at 8 KB), and note that the server
    /// turns a literal `\n` in it into a line break.
    @discardableResult
    public func publish(_ message: Message, attachment data: Data, filename: String? = nil) async throws -> Event {
        try checkName(message.topic)
        if let s = message.sequenceID { try checkName(s) }
        if message.attach != nil {
            throw NtfyError.invalidMessage("a message can't have both an uploaded attachment and an attach URL")
        }
        // Without a name the server may take small text data as the message itself instead of a file.
        let req = try uploadRequest(message, filename: filename ?? message.filename ?? "attachment", body: data)
        return try await event(from: send(req))
    }

    /// Upload a file from disk as the message's attachment, without reading it into memory first. Otherwise works
    /// like ``publish(_:attachment:filename:)``. The name shown in the app is `filename`, else `message.filename`,
    /// else the file's own name.
    ///
    /// `URLSession` streams the upload from the file, so large files (a video clip, a log archive) don't have to
    /// fit in memory. The server still applies its attachment size limit (15 MB by default) and answers 413 when
    /// the file is too big. Don't change or delete the file while it's being sent.
    ///
    /// The client's own session doesn't follow redirects for file uploads, because not every platform sends the
    /// file again after one: a redirect throws ``NtfyError/invalidResponse(_:)`` naming the new location, so you
    /// can point `baseURL` there. A session you passed in handles redirects its own way.
    ///
    /// - Throws: ``NtfyError/invalidMessage(_:)`` if `fileURL` isn't a local file URL or doesn't point to a
    ///   readable regular file (symbolic links are followed), before anything is sent.
    @discardableResult
    public func publish(_ message: Message, attachmentFile fileURL: URL, filename: String? = nil) async throws -> Event {
        try checkName(message.topic)
        if let s = message.sequenceID { try checkName(s) }
        if message.attach != nil {
            throw NtfyError.invalidMessage("a message can't have both an uploaded attachment and an attach URL")
        }
        try Self.checkRegularFile(fileURL)
        let name = filename ?? message.filename ?? (fileURL.lastPathComponent.isEmpty ? "attachment" : fileURL.lastPathComponent)
        let req = try uploadRequest(message, filename: name, body: nil)
        return try await event(from: send(req, fromFile: fileURL))
    }

    /// Publish a UnifiedPush message (`X-UnifiedPush: 1`): the body is sent as is, never trimmed or turned into an
    /// attachment, and Firebase is skipped. The server stores UTF-8 bodies as text and anything else base64
    /// encoded; ``Event/messageData`` gives the original bytes back either way. Only the first message-limit bytes
    /// (4096 by default) are kept, and an empty body is rejected before anything is sent. For app servers pushing to
    /// a UnifiedPush endpoint on ntfy. On servers with subscriber-based rate limiting (like ntfy.sh) the topic needs
    /// a subscriber first; otherwise the server answers 507, or 410 for an abandoned topic.
    @discardableResult
    public func publishUnifiedPush(topic: String, body: Data) async throws -> Event {
        try checkName(topic)
        guard !body.isEmpty else { throw NtfyError.invalidMessage("UnifiedPush body is empty") }
        var req = request("POST", [topic], body: body)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "X-UnifiedPush")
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
    /// - Parameters:
    ///   - topics: one or more topic names.
    ///   - since: where to start in the cache. Nil returns everything the server still has.
    ///   - scheduled: also return messages whose delayed delivery hasn't happened yet.
    ///   - filter: only return messages that match.
    public func poll(
        topics: [String], since: Since? = nil, scheduled: Bool = false, filter: Filter = Filter()
    ) async throws -> [Event] {
        try await pollResult(topics: topics, since: since, scheduled: scheduled, filter: filter).events
    }

    /// Like ``poll(topics:since:scheduled:filter:)``, and also says whether the server cut the replay short because
    /// the topic's cache was over its size cap.
    public func pollResult(
        topics: [String], since: Since? = nil, scheduled: Bool = false, filter: Filter = Filter()
    ) async throws -> PollResult {
        var q = try subscribeQuery(topics: topics, since: since, filter: filter)
        q.insert(URLQueryItem(name: "poll", value: "1"), at: 0)
        if scheduled { q.append(URLQueryItem(name: "scheduled", value: "1")) }
        let req = request("GET", [topics.joined(separator: ","), "json"], query: q)
        let (data, response) = try await sendForResponse(req)
        let events = try Self.events(in: data).filter { $0.event != .keepalive && $0.event != .open }
        return PollResult(events: events, truncated: response.value(forHTTPHeaderField: "X-Messages-Truncated") == "1")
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
            // Only unreserved characters go as is: Go reads '+' as a space and drops any pair with a ';'.
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~,")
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

    func uploadRequest(_ message: Message, filename: String, body: Data?) throws -> URLRequest {
        var m = message
        m.filename = filename
        var req = request("PUT", [m.topic], body: body)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if let text = m.message { req.setValue(headerValue(text), forHTTPHeaderField: "X-Message") }
        for (k, v) in try m.headerFields() { req.setValue(headerValue(v), forHTTPHeaderField: k) }
        return req
    }

    /// Checks that `url` is a file URL for a regular file (after following symbolic links) this process can read.
    static func checkRegularFile(_ url: URL) throws {
        guard url.isFileURL else {
            throw NtfyError.invalidMessage("\(url.absoluteString) is not a file URL")
        }
        let path = url.resolvingSymlinksInPath().path
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw NtfyError.invalidMessage("no file at \(url.path)")
        }
        let type: FileAttributeType?
        do {
            type = try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType
        } catch {
            throw NtfyError.invalidMessage("can't read \(url.path): \(error.localizedDescription)")
        }
        guard !isDirectory.boolValue, type == .typeRegular else {
            throw NtfyError.invalidMessage("\(url.path) is not a regular file")
        }
        guard fm.isReadableFile(atPath: path) else {
            throw NtfyError.invalidMessage("\(url.path) is not readable")
        }
    }

    func send(_ request: URLRequest, fromFile file: URL? = nil, followRedirects: Bool = true) async throws -> Data {
        try await sendForResponse(request, fromFile: file, followRedirects: followRedirects).0
    }

    func sendForResponse(
        _ request: URLRequest, fromFile file: URL? = nil, followRedirects: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, HTTPURLResponse)
        if let file {
            (data, response) = try await session.upload(request, fromFile: file)
            if (300..<400).contains(response.statusCode) {
                let to = response.value(forHTTPHeaderField: "Location") ?? "another URL"
                throw NtfyError.invalidResponse(
                    "the server redirected the upload (\(response.statusCode)) to \(to); use that address as baseURL")
            }
        } else if !followRedirects {
            (data, response) = try await session.fetch(request, taskDescription: CredentialStrippingRedirectDelegate.noRedirectMarker)
            if (300..<400).contains(response.statusCode) {
                let to = response.value(forHTTPHeaderField: "Location") ?? "another URL"
                throw NtfyError.invalidResponse(
                    "the server redirected the request (\(response.statusCode)) to \(to); use that address as baseURL")
            }
        } else {
            (data, response) = try await session.fetch(request)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw NtfyError.from(status: response.statusCode, body: data)
        }
        return (data, response)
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
