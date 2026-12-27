import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// How the server turns a JSON payload into the notification's title, message and priority. See
/// [message templating](https://docs.ntfy.sh/publish/#message-templating) in the ntfy docs.
public struct Template: Sendable, Hashable {
    enum Kind: Sendable, Hashable {
        case inline(title: String?, message: String?, priority: String?)
        case named(String)
    }

    let kind: Kind

    /// Inline Go templates, rendered with the payload as data. A nil argument falls back to the matching
    /// ``Message`` field, which the server then also treats as a template. Templating `priority` needs ntfy 2.17
    /// or newer; the result must be a priority the server accepts, such as `5` or `high`.
    public static func inline(title: String? = nil, message: String? = nil, priority: String? = nil) -> Template {
        Template(kind: .inline(title: title, message: message, priority: priority))
    }

    /// A template file on the server, named without the `.yml` extension: one of the built-in ones (``github``,
    /// ``grafana``, ``alertmanager``) or a custom one from the server's template directory. Needs ntfy 2.14 or
    /// newer.
    ///
    /// The title, message and priority on ``Message`` are used for keys the file doesn't set. The built-in files
    /// set no priority, so `Message.priority` applies; servers before 2.32 ignore it. Outside inline mode the
    /// server turns a literal `\n` in the message text into a line break.
    public static func named(_ name: String) -> Template {
        Template(kind: .named(name))
    }

    /// The server's built-in template for GitHub webhooks.
    public static let github = Template.named("github")
    /// The server's built-in template for Grafana alert webhooks.
    public static let grafana = Template.named("grafana")
    /// The server's built-in template for Alertmanager webhooks.
    public static let alertmanager = Template.named("alertmanager")
}

extension NtfyClient {
    /// Publish a JSON payload and let the server render the notification from it with `template`. Use this to
    /// forward a webhook body (GitHub, Grafana, Alertmanager or your own) without writing the formatting yourself.
    ///
    /// `message` gives the topic and the other publish parameters (tags, click, actions, delay and so on). Its
    /// `attach` and `filename` must be nil, since the server skips templating when either is set. `json` is sent
    /// as is; the server rejects a body that isn't JSON (error `40042`) or is over its limit (128 KB unless the
    /// message limit is higher).
    ///
    /// Templates travel in headers, so keep them short if a proxy sits in front of the server.
    @discardableResult
    public func publish(_ message: Message, template: Template, json: Data) async throws -> Event {
        try checkName(message.topic)
        if let s = message.sequenceID { try checkName(s) }
        if message.attach != nil || message.filename != nil {
            throw NtfyError.invalidMessage("templated messages can't have an attach URL or a filename")
        }
        guard let text = String(data: json, encoding: .utf8),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw NtfyError.invalidMessage("template payload must be non-empty UTF-8 JSON")
        }
        var fields = try message.headerFields()
        if let text = message.message { fields.append(("X-Message", text)) }
        switch template.kind {
        case .inline(let title, let text, let priority):
            func set(_ name: String, _ value: String?) {
                guard let value else { return }
                fields.removeAll { $0.0 == name }
                fields.append((name, value))
            }
            set("X-Title", title)
            set("X-Message", text)
            set("X-Priority", priority)
            fields.append(("X-Template", "yes"))
        case .named(let name):
            try checkTemplateName(name)
            fields.append(("X-Template", name))
        }
        var req = request("POST", [message.topic], body: json)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in fields { req.setValue(headerValue(v), forHTTPHeaderField: k) }
        return try await event(from: send(req))
    }

    /// Like ``publish(_:template:json:)-9upeh`` for JSON you already have as text, such as a webhook body.
    @discardableResult
    public func publish(_ message: Message, template: Template, json: String) async throws -> Event {
        try await publish(message, template: template, json: Data(json.utf8))
    }

    /// Like ``publish(_:template:json:)-9upeh``, encoding `payload` to JSON first.
    @discardableResult
    public func publish(
        _ message: Message, template: Template, payload: some Encodable, encoder: JSONEncoder = JSONEncoder()
    ) async throws -> Event {
        try await publish(message, template: template, json: try encoder.encode(payload))
    }
}

/// Server rule for template file names: `^[-_A-Za-z0-9]+$`. Yes/no words turn on inline mode instead, so they
/// can't name a file.
func checkTemplateName(_ name: String) throws {
    let ok = !name.isEmpty && name.utf8.allSatisfy { c in
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2D || c == 0x5F
    }
    let reserved = ["1", "yes", "true", "0", "no", "false"].contains(name.lowercased())
    if !ok || reserved {
        throw NtfyError.invalidMessage("template name must be letters, digits, - or _ and not a yes/no word: \(name)")
    }
}
