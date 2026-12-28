import Foundation

/// The kind of event the server sent.
public enum EventType: Sendable, Equatable, Hashable, Codable {
    case open
    case keepalive
    case message
    case messageDelete
    case messageClear
    case pollRequest
    /// A type this library doesn't know yet, as received from the server. It encodes as its name, so
    /// `.unknown("message")` decodes back as ``message``.
    case unknown(String)

    init(_ raw: String) {
        switch raw {
        case "open": self = .open
        case "keepalive": self = .keepalive
        case "message": self = .message
        case "message_delete": self = .messageDelete
        case "message_clear": self = .messageClear
        case "poll_request": self = .pollRequest
        default: self = .unknown(raw)
        }
    }

    public var rawValue: String {
        switch self {
        case .open: return "open"
        case .keepalive: return "keepalive"
        case .message: return "message"
        case .messageDelete: return "message_delete"
        case .messageClear: return "message_clear"
        case .pollRequest: return "poll_request"
        case .unknown(let s): return s
        }
    }

    public init(from decoder: Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// A file attached to a message.
public struct Attachment: Sendable, Equatable, Codable {
    public var name: String
    public var url: URL?
    /// MIME type; only set for files uploaded to the server.
    public var type: String?
    /// Size in bytes; only set for files uploaded to the server.
    public var size: Int64?
    /// When the server deletes the file; only set for files uploaded to the server.
    public var expires: Date?

    enum CodingKeys: String, CodingKey { case name, url, type, size, expires }

    public init(name: String, url: URL? = nil, type: String? = nil, size: Int64? = nil, expires: Date? = nil) {
        self.name = name
        self.url = url
        self.type = type
        self.size = size
        self.expires = expires.map(wholeSeconds)
    }

    /// Writes the same JSON shape the server sends.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(url?.absoluteString, forKey: .url)
        try c.encodeIfPresent(type, forKey: .type)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encodeIfPresent(expires.map { unixSeconds($0) }, forKey: .expires)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? ""
        url = ((try? c.decodeIfPresent(String.self, forKey: .url)) ?? nil).flatMap(URL.init(string:))
        type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? nil
        size = (try? c.decodeIfPresent(Int64.self, forKey: .size)) ?? nil
        expires = ((try? c.decodeIfPresent(Int64.self, forKey: .expires)) ?? nil).map {
            Date(timeIntervalSince1970: TimeInterval($0))
        }
    }
}

/// One message or control event, as returned by publish, poll and subscribe.
/// See [the JSON message format](https://docs.ntfy.sh/subscribe/api/#json-message-format).
///
/// `Event` is `Codable`: encoding writes the server's JSON format (times as Unix seconds) with the fields this
/// library models, so events can be stored and decoded again later. Fields it doesn't model, such as action ids,
/// are not kept.
public struct Event: Sendable, Equatable, Codable {
    public var id: String
    public var time: Date
    public var expires: Date?
    public var event: EventType
    /// Topic, or a comma-separated list of topics for `open` events on a multi-topic subscription.
    public var topic: String
    public var sequenceID: String?
    public var message: String?
    public var title: String?
    public var tags: [String]
    public var priority: Priority?
    public var click: URL?
    public var icon: URL?
    public var actions: [Action]
    public var attachment: Attachment?
    /// `text/markdown` when the message was published as Markdown.
    public var contentType: String?
    /// `base64` when `message` holds base64 of a binary body (UnifiedPush), otherwise nil.
    public var encoding: String?
    /// On a `poll_request` event, the id of the message the client should fetch (iOS instant notifications).
    public var pollID: String?

    /// True for `message` events.
    public var isMessage: Bool { event == .message }
    /// True if the message was published as Markdown.
    public var isMarkdown: Bool { contentType?.lowercased().hasPrefix("text/markdown") == true }
    /// The message body as bytes: base64-decoded when ``encoding`` is `base64`, otherwise its UTF-8. Nil without a
    /// body or when the base64 doesn't decode.
    public var messageData: Data? {
        guard let message else { return nil }
        if encoding?.lowercased() == "base64" { return Data(base64Encoded: message) }
        return Data(message.utf8)
    }

    enum CodingKeys: String, CodingKey {
        case id, time, expires, event, topic, message, title, tags, priority, click, icon, actions, attachment
        case sequenceID = "sequence_id"
        case contentType = "content_type"
        case encoding
        case pollID = "poll_id"
    }

    /// Builds an event by hand, for tests and previews. `time` and `expires` are cut to whole seconds, as on the
    /// wire, so the event encodes and decodes back equal. Setting them later keeps whatever you assign.
    public init(
        id: String, time: Date, expires: Date? = nil, event: EventType = .message, topic: String,
        sequenceID: String? = nil, message: String? = nil, title: String? = nil, tags: [String] = [],
        priority: Priority? = nil, click: URL? = nil, icon: URL? = nil, actions: [Action] = [],
        attachment: Attachment? = nil, contentType: String? = nil, encoding: String? = nil, pollID: String? = nil
    ) {
        self.id = id
        self.time = wholeSeconds(time)
        self.expires = expires.map(wholeSeconds)
        self.event = event
        self.topic = topic
        self.sequenceID = sequenceID
        self.message = message
        self.title = title
        self.tags = tags
        self.priority = priority
        self.click = click
        self.icon = icon
        self.actions = actions
        self.attachment = attachment
        self.contentType = contentType
        self.encoding = encoding
        self.pollID = pollID
    }

    /// Writes the same JSON shape the server sends. Empty and missing fields are left out.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(unixSeconds(time), forKey: .time)
        try c.encodeIfPresent(expires.map { unixSeconds($0) }, forKey: .expires)
        try c.encode(event, forKey: .event)
        try c.encode(topic, forKey: .topic)
        try c.encodeIfPresent(sequenceID, forKey: .sequenceID)
        try c.encodeIfPresent(message, forKey: .message)
        try c.encodeIfPresent(title, forKey: .title)
        if !tags.isEmpty { try c.encode(tags, forKey: .tags) }
        try c.encodeIfPresent(priority?.rawValue, forKey: .priority)
        try c.encodeIfPresent(click?.absoluteString, forKey: .click)
        try c.encodeIfPresent(icon?.absoluteString, forKey: .icon)
        if !actions.isEmpty { try c.encode(actions, forKey: .actions) }
        try c.encodeIfPresent(attachment, forKey: .attachment)
        try c.encodeIfPresent(contentType, forKey: .contentType)
        try c.encodeIfPresent(encoding, forKey: .encoding)
        try c.encodeIfPresent(pollID, forKey: .pollID)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func opt<T: Decodable>(_ t: T.Type, _ k: CodingKeys) -> T? { (try? c.decodeIfPresent(t, forKey: k)) ?? nil }
        // Lenient on purpose: an event type a newer server adds shouldn't break the stream.
        id = opt(String.self, .id) ?? ""
        time = Date(timeIntervalSince1970: TimeInterval(opt(Int64.self, .time) ?? 0))
        expires = opt(Int64.self, .expires).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        event = EventType(opt(String.self, .event) ?? "message")
        topic = opt(String.self, .topic) ?? ""
        sequenceID = opt(String.self, .sequenceID)
        message = opt(String.self, .message)
        title = opt(String.self, .title)
        tags = opt([String].self, .tags) ?? []
        priority = opt(Int.self, .priority).flatMap(Priority.init(rawValue:))
        click = opt(String.self, .click).flatMap(URL.init(string:))
        icon = opt(String.self, .icon).flatMap(URL.init(string:))
        actions = opt([Action].self, .actions) ?? []
        attachment = opt(Attachment.self, .attachment)
        contentType = opt(String.self, .contentType)
        encoding = opt(String.self, .encoding)
        pollID = opt(String.self, .pollID)
    }
}

/// Unix seconds, rounded down, as ntfy writes times. Out-of-range dates are clamped.
func unixSeconds(_ d: Date) -> Int64 {
    let t = d.timeIntervalSince1970.rounded(.down)
    guard t.isFinite else { return 0 }
    return Int64(exactly: t) ?? (t < 0 ? Int64.min : Int64.max)
}

/// The same date with the fraction of a second dropped, as it comes back from the wire.
func wholeSeconds(_ d: Date) -> Date { Date(timeIntervalSince1970: TimeInterval(unixSeconds(d))) }
