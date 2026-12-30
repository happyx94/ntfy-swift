import Foundation

/// Errors thrown by ``NtfyClient``. Network failures come through as `URLError` (`.cancelled` when the task
/// is cancelled).
public enum NtfyError: Error, Sendable, Equatable {
    /// The base URL isn't a plain `http` or `https` URL.
    case invalidBaseURL(String)
    /// A credential or extra header that can't be sent: it's empty or has a line break or NUL in it, or a Basic
    /// user name has a `:`. The value names the header, never its content.
    case invalidHeader(String)
    /// A topic or sequence id that the server would reject: it must be 1 to 64 letters, digits, `-` or `_`.
    case invalidTopic(String)
    /// The message can't be sent as given.
    case invalidMessage(String)
    /// The server answered with an error. `code` is ntfy's own error code, such as 40301, when it sent one.
    case server(status: Int, code: Int?, message: String, link: String?)
    /// The server's answer couldn't be read.
    case invalidResponse(String)

    /// HTTP status for ``server(status:code:message:link:)``, otherwise nil.
    public var status: Int? {
        if case .server(let status, _, _, _) = self { return status }
        return nil
    }

    /// ntfy's own error code for ``server(status:code:message:link:)``, otherwise nil.
    public var code: Int? {
        if case .server(_, let code, _, _) = self { return code }
        return nil
    }

    /// The user missed the deadline to accept the server's current terms of service (403, code 40303, ntfy 2.41+).
    /// Publishing, polling, subscribing and changes to reservations and synced subscriptions fail this way until
    /// ``NtfyClient/acceptTerms()`` succeeds; the error's `link` is the terms URL.
    public var isTermsNotAccepted: Bool { code == 40303 }

    /// Worth retrying later: request timeout (408), rate limited (429) or a server-side failure (5xx).
    public var isTransient: Bool {
        guard let status else { return false }
        return status == 408 || status == 429 || status >= 500
    }
}

extension NtfyError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let why): return "invalid ntfy base URL: \(why)"
        case .invalidHeader(let name): return "invalid header value for \(name)"
        case .invalidTopic(let name): return "invalid topic or sequence id: \(name)"
        case .invalidMessage(let why): return "invalid message: \(why)"
        case .server(let status, let code, let message, _):
            return "ntfy server error \(status)\(code.map { " (\($0))" } ?? ""): \(message)"
        case .invalidResponse(let why): return "unexpected ntfy response: \(why)"
        }
    }
}

extension NtfyError {
    private struct Body: Decodable {
        var code: Int?
        var error: String?
        var link: String?
    }

    /// Builds the error for a non-2xx answer. The body is ntfy's JSON error when the server sent one; anything else
    /// (a proxy's HTML page, say) is cut to a short excerpt.
    static func from(status: Int, body: Data) -> NtfyError {
        if let b = try? JSONDecoder().decode(Body.self, from: body), b.error != nil || b.code != nil {
            return .server(status: status, code: b.code, message: b.error ?? "HTTP \(status)", link: b.link)
        }
        var text = String(decoding: body.prefix(300), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = "HTTP \(status)" }
        return .server(status: status, code: nil, message: text, link: nil)
    }
}

/// ntfy topic and sequence id rule: `^[-_A-Za-z0-9]{1,64}$`.
func validName(_ s: String) -> Bool {
    guard (1...64).contains(s.utf8.count) else { return false }
    return s.utf8.allSatisfy { c in
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2D || c == 0x5F
    }
}

func checkName(_ s: String) throws {
    if !validName(s) { throw NtfyError.invalidTopic(s) }
}

/// Header-safe form of a value. Printable ASCII goes as is; anything else (non-ASCII, line breaks) is sent as an
/// RFC 2047 encoded word, which the ntfy server decodes for every header.
func headerValue(_ s: String) -> String {
    if s.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) && !s.contains("=?") { return s }
    return "=?UTF-8?B?" + Data(s.utf8).base64EncodedString() + "?="
}
