import Foundation

/// The kind of event the server sent.
public enum EventType: Sendable, Equatable, Hashable {
    case open
    case keepalive
    case message
    case messageDelete
    case messageClear
    case pollRequest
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
}

/// A file attached to a message.
public struct Attachment: Sendable, Equatable, Decodable {
    public var name: String
    public var url: URL?
    /// MIME type; only set for files uploaded to the server.
    public var type: String?
    /// Size in bytes; only set for files uploaded to the server.
    public var size: Int64?
    /// When the server deletes the file; only set for files uploaded to the server.
    public var expires: Date?

    enum CodingKeys: String, CodingKey { case name, url, type, size, expires }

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
public struct Event: Sendable, Equatable, Decodable {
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

    /// True for `message` events.
    public var isMessage: Bool { event == .message }
    /// True if the message was published as Markdown.
    public var isMarkdown: Bool { contentType?.lowercased().hasPrefix("text/markdown") == true }

    enum CodingKeys: String, CodingKey {
        case id, time, expires, event, topic, message, title, tags, priority, click, icon, actions, attachment
        case sequenceID = "sequence_id"
        case contentType = "content_type"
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
    }
}
