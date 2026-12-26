import Foundation

/// Message priority. ntfy sends 1 to 5 on the wire; 3 is the default.
public enum Priority: Int, Sendable, Codable, CaseIterable, Comparable {
    case min = 1
    case low = 2
    case `default` = 3
    case high = 4
    case max = 5

    /// Alias for ``max``; ntfy calls it "urgent" in its docs and filters.
    public static let urgent = Priority.max

    public static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }
}

/// A message to publish.
///
/// Only `topic` is required. Everything else maps to one ntfy publish parameter; see
/// [the ntfy publish docs](https://docs.ntfy.sh/publish/) for what each one does on the phone.
///
/// ```swift
/// var m = Message(topic: "backups", message: "Nightly backup failed", title: "nas01")
/// m.priority = .high
/// m.tags = ["warning", "floppy_disk"]
/// m.actions = [.view(label: "Logs", url: URL(string: "https://nas01.example.com/logs")!)]
/// ```
public struct Message: Sendable, Equatable {
    /// Topic to publish to: 1 to 64 letters, digits, `-` or `_`.
    public var topic: String
    /// Body. The server uses "triggered" when it's empty. Bodies over the server's message limit (4096 bytes by
    /// default) are turned into an attachment by the server.
    public var message: String?
    public var title: String?
    public var priority: Priority?
    /// Tags. Names that match an emoji short code, such as `warning` or `tada`, show as emojis.
    public var tags: [String]
    /// Opened when the notification is tapped.
    public var click: URL?
    /// URL of a file to attach, as an alternative to uploading one.
    public var attach: URL?
    /// File name shown for the attachment.
    public var filename: String?
    public var icon: URL?
    /// Render `message` as Markdown (web app and desktop only).
    public var markdown: Bool
    /// Up to three action buttons.
    public var actions: [Action]
    /// Delayed delivery: a duration (`30m`), a Unix time stamp, or natural language (`tomorrow, 10am`).
    public var delay: String?
    /// IANA time zone used to read a natural language `delay`.
    public var timezone: String?
    /// Also send as e-mail to this address, if the server allows it.
    public var email: String?
    /// Also place a phone call to this number (or `yes`), if the server allows it.
    public var call: String?
    /// Publish into this sequence to update an earlier notification. Same rules as a topic name.
    public var sequenceID: String?
    /// Set to `false` to keep the message out of the server's cache.
    public var cache: Bool
    /// Set to `false` to skip Firebase delivery.
    public var firebase: Bool

    public init(
        topic: String, message: String? = nil, title: String? = nil, priority: Priority? = nil, tags: [String] = [],
        click: URL? = nil, attach: URL? = nil, filename: String? = nil, icon: URL? = nil, markdown: Bool = false,
        actions: [Action] = [], delay: String? = nil, timezone: String? = nil, email: String? = nil,
        call: String? = nil, sequenceID: String? = nil, cache: Bool = true, firebase: Bool = true
    ) {
        self.topic = topic
        self.message = message
        self.title = title
        self.priority = priority
        self.tags = tags
        self.click = click
        self.attach = attach
        self.filename = filename
        self.icon = icon
        self.markdown = markdown
        self.actions = actions
        self.delay = delay
        self.timezone = timezone
        self.email = email
        self.call = call
        self.sequenceID = sequenceID
        self.cache = cache
        self.firebase = firebase
    }
}

extension Message {
    /// Body for publishing as JSON to the server root.
    func jsonBody() throws -> Data {
        var o: [String: Any] = ["topic": topic]
        if let message { o["message"] = message }
        if let title { o["title"] = title }
        if let priority { o["priority"] = priority.rawValue }
        if !tags.isEmpty { o["tags"] = tags }
        if let click { o["click"] = click.absoluteString }
        if let attach { o["attach"] = attach.absoluteString }
        if let filename { o["filename"] = filename }
        if let icon { o["icon"] = icon.absoluteString }
        if markdown { o["markdown"] = true }
        if !actions.isEmpty { o["actions"] = try actions.map { try $0.jsonObject() } }
        if let delay { o["delay"] = delay }
        if let timezone { o["timezone"] = timezone }
        if let email { o["email"] = email }
        if let call { o["call"] = call }
        if let sequenceID { o["sequence_id"] = sequenceID }
        if !cache { o["cache"] = "no" }
        if !firebase { o["firebase"] = "no" }
        return try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
    }

    /// Publish parameters as headers. `message` is not included; it goes in the body, or in `X-Message` when the
    /// body is an attachment.
    func headerFields() throws -> [(String, String)] {
        var h: [(String, String)] = []
        if let title { h.append(("X-Title", title)) }
        if let priority { h.append(("X-Priority", String(priority.rawValue))) }
        if !tags.isEmpty { h.append(("X-Tags", tags.joined(separator: ","))) }
        if let click { h.append(("X-Click", click.absoluteString)) }
        if let attach { h.append(("X-Attach", attach.absoluteString)) }
        if let filename { h.append(("X-Filename", filename)) }
        if let icon { h.append(("X-Icon", icon.absoluteString)) }
        if markdown { h.append(("X-Markdown", "yes")) }
        if !actions.isEmpty {
            let data = try JSONSerialization.data(
                withJSONObject: try actions.map { try $0.jsonObject() }, options: [.sortedKeys])
            h.append(("X-Actions", String(decoding: data, as: UTF8.self)))
        }
        if let delay { h.append(("X-Delay", delay)) }
        if let timezone { h.append(("X-Timezone", timezone)) }
        if let email { h.append(("X-Email", email)) }
        if let call { h.append(("X-Call", call)) }
        if let sequenceID { h.append(("X-Sequence-ID", sequenceID)) }
        if !cache { h.append(("X-Cache", "no")) }
        if !firebase { h.append(("X-Firebase", "no")) }
        return h
    }
}
