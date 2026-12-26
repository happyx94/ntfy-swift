import Foundation

/// An action button on a notification. See [action buttons](https://docs.ntfy.sh/publish/#action-buttons).
public enum Action: Sendable, Equatable {
    /// Open a website or app link.
    case view(label: String, url: URL, clear: Bool = false)
    /// Send an HTTP request from the phone. The method defaults to POST on the phone.
    case http(
        label: String, url: URL, method: String? = nil, headers: [String: String] = [:], body: String? = nil,
        clear: Bool = false)
    /// Send an Android broadcast intent.
    case broadcast(label: String, intent: String? = nil, extras: [String: String] = [:], clear: Bool = false)
    /// Copy a value to the clipboard.
    case copy(label: String, value: String, clear: Bool = false)
    /// An action type this library doesn't know yet, as received from the server. Publishing one throws.
    case other(type: String, label: String, fields: [String: String])

    public var label: String {
        switch self {
        case .view(let label, _, _), .http(let label, _, _, _, _, _), .broadcast(let label, _, _, _),
            .copy(let label, _, _), .other(_, let label, _):
            return label
        }
    }

    func jsonObject() throws -> [String: Any] {
        var o: [String: Any]
        let shouldClear: Bool
        switch self {
        case .view(let label, let url, let clear):
            o = ["action": "view", "label": label, "url": url.absoluteString]
            shouldClear = clear
        case .http(let label, let url, let method, let headers, let body, let clear):
            o = ["action": "http", "label": label, "url": url.absoluteString]
            if let method { o["method"] = method }
            if !headers.isEmpty { o["headers"] = headers }
            if let body { o["body"] = body }
            shouldClear = clear
        case .broadcast(let label, let intent, let extras, let clear):
            o = ["action": "broadcast", "label": label]
            if let intent { o["intent"] = intent }
            if !extras.isEmpty { o["extras"] = extras }
            shouldClear = clear
        case .copy(let label, let value, let clear):
            o = ["action": "copy", "label": label, "value": value]
            shouldClear = clear
        case .other(let type, _, _):
            throw NtfyError.invalidMessage("can't publish unknown action type \(type)")
        }
        if shouldClear { o["clear"] = true }
        return o
    }
}

extension Action: Decodable {
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func str(_ k: String) -> String? { (try? c.decodeIfPresent(String.self, forKey: Key(k))) ?? nil }
        func map(_ k: String) -> [String: String] {
            ((try? c.decodeIfPresent([String: String].self, forKey: Key(k))) ?? nil) ?? [:]
        }
        let type = str("action") ?? ""
        let label = str("label") ?? ""
        let clear = ((try? c.decodeIfPresent(Bool.self, forKey: Key("clear"))) ?? nil) ?? false
        let url = str("url").flatMap(URL.init(string:))
        switch type {
        case "view" where url != nil:
            self = .view(label: label, url: url!, clear: clear)
        case "http" where url != nil:
            self = .http(
                label: label, url: url!, method: str("method"), headers: map("headers"), body: str("body"),
                clear: clear)
        case "broadcast":
            self = .broadcast(label: label, intent: str("intent"), extras: map("extras"), clear: clear)
        case "copy":
            self = .copy(label: label, value: str("value") ?? "", clear: clear)
        default:
            var fields: [String: String] = [:]
            for k in c.allKeys where k.stringValue != "action" && k.stringValue != "label" {
                if let s = str(k.stringValue) { fields[k.stringValue] = s }
            }
            self = .other(type: type, label: label, fields: fields)
        }
    }
}
