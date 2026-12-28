import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

extension NtfyClient {
    /// Whether the server is healthy (`GET /v1/health`). Meant for monitoring; use ``readiness()`` to decide whether
    /// to send clients to a node. Doesn't need credentials.
    ///
    /// An unhealthy server answers 503 with the same JSON body, which comes back as `healthy == false` rather than
    /// an error.
    public func health() async throws -> ServerHealth {
        try await statusCall(["v1", "health"], ServerHealth.self, what: "a health status")
    }

    /// Whether a load balancer should send clients to this server (`GET /v1/ready`, ntfy 2.31 and newer). A passive
    /// or draining cluster node is healthy but not ready. Doesn't need credentials.
    ///
    /// A not-ready server answers 503 with the same JSON body, which comes back as `ready == false` rather than an
    /// error. An older server without the endpoint answers 404, which throws.
    public func readiness() async throws -> ServerReadiness {
        try await statusCall(["v1", "ready"], ServerReadiness.self, what: "a readiness status")
    }

    /// How many messages the server has published since it started, and the recent rate (`GET /v1/stats`). Public,
    /// doesn't need credentials.
    public func stats() async throws -> ServerStats {
        let data = try await send(request("GET", ["v1", "stats"]))
        return try decode(ServerStats.self, from: data, what: "server stats")
    }

    /// The server's version, build commit and build date (`GET /v1/version`, ntfy 2.17 and newer). Needs an admin
    /// login; other users get a 401, and a server without auth set up answers 404.
    public func serverVersion() async throws -> ServerVersion {
        let data = try await send(request("GET", ["v1", "version"]))
        return try decode(ServerVersion.self, from: data, what: "a server version")
    }

    /// GET that treats a 503 with a decodable body as an answer, not an error.
    func statusCall<T: Decodable>(_ path: [String], _ type: T.Type, what: String) async throws -> T {
        let (data, response) = try await session.fetch(request("GET", path))
        switch response.statusCode {
        case 200..<300:
            return try decode(type, from: data, what: what)
        case 503:
            if let value = try? JSONDecoder().decode(type, from: data) { return value }
            throw NtfyError.from(status: 503, body: data)
        default:
            throw NtfyError.from(status: response.statusCode, body: data)
        }
    }
}

/// Answer of ``NtfyClient/health()``.
public struct ServerHealth: Sendable, Equatable, Decodable {
    public var healthy: Bool
    /// Cluster role, `active` or `passive`. Nil on servers older than ntfy 2.31.
    public var role: String?

    public init(healthy: Bool, role: String? = nil) {
        self.healthy = healthy
        self.role = role
    }

    enum CodingKeys: String, CodingKey { case healthy, role }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        healthy = try c.decode(Bool.self, forKey: .healthy)
        role = try c.decodeIfPresent(String.self, forKey: .role).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Answer of ``NtfyClient/readiness()``.
public struct ServerReadiness: Sendable, Equatable, Decodable {
    public var ready: Bool
    /// Cluster role, `active` or `passive`.
    public var role: String?
    /// True while the node is shutting down and handing its clients to other nodes.
    public var draining: Bool

    public init(ready: Bool, role: String? = nil, draining: Bool = false) {
        self.ready = ready
        self.role = role
        self.draining = draining
    }

    enum CodingKeys: String, CodingKey { case ready, role, draining }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ready = try c.decode(Bool.self, forKey: .ready)
        role = try c.decodeIfPresent(String.self, forKey: .role).flatMap { $0.isEmpty ? nil : $0 }
        draining = try c.decodeIfPresent(Bool.self, forKey: .draining) ?? false
    }
}

/// Answer of ``NtfyClient/stats()``.
public struct ServerStats: Sendable, Equatable, Decodable {
    /// Messages published since the server started.
    public var messages: Int64
    /// Average messages per second over the server's recent history.
    public var messagesRate: Double

    public init(messages: Int64, messagesRate: Double) {
        self.messages = messages
        self.messagesRate = messagesRate
    }

    enum CodingKeys: String, CodingKey {
        case messages
        case messagesRate = "messages_rate"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messages = try c.decode(Int64.self, forKey: .messages)
        messagesRate = try c.decodeIfPresent(Double.self, forKey: .messagesRate) ?? 0
    }
}

/// Answer of ``NtfyClient/serverVersion()``.
public struct ServerVersion: Sendable, Equatable, Decodable {
    /// Release version, for example `2.39.0`.
    public var version: String
    /// Build commit.
    public var commit: String
    /// Build date as the server reports it.
    public var date: String

    public init(version: String, commit: String = "", date: String = "") {
        self.version = version
        self.commit = commit
        self.date = date
    }

    enum CodingKeys: String, CodingKey { case version, commit, date }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(String.self, forKey: .version)
        commit = try c.decodeIfPresent(String.self, forKey: .commit) ?? ""
        date = try c.decodeIfPresent(String.self, forKey: .date) ?? ""
    }
}

/// Answer of ``NtfyClient/pollResult(topics:since:scheduled:filter:)``.
public struct PollResult: Sendable, Equatable {
    public var events: [Event]
    /// True when the server cut the replay short (`X-Messages-Truncated: 1`): it sends only the newest messages that
    /// fit its size cap (10 MB per topic, ntfy 2.28 and newer), so older ones are missing. Polling with the last
    /// id you saw as `since` keeps replays small.
    public var truncated: Bool

    public init(events: [Event], truncated: Bool = false) {
        self.events = events
        self.truncated = truncated
    }
}
