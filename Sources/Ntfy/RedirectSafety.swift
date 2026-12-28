import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Follows redirects but removes credential headers when a redirect leads to another origin (scheme, host or
/// port), so an ntfy token never reaches a host you didn't point the client at.
///
/// `Authorization`, `Proxy-Authorization`, `Cookie` and `X-Token` (which carries the token to delete in
/// ``NtfyClient/deleteAccessToken(_:)``) are always removed, plus any names in `sensitiveHeaders`.
/// Moving from `http` to `https` on the same host keeps them. URLs that can't be parsed count as another origin.
///
/// ``NtfyClient`` uses this delegate for the sessions it creates. If you pass your own `URLSession`, give it one:
///
/// ```swift
/// let delegate = CredentialStrippingRedirectDelegate(sensitiveHeaders: ["X-Proxy-Key"])
/// let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
/// ```
public final class CredentialStrippingRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    public static let credentialHeaders = ["Authorization", "Proxy-Authorization", "Cookie", "X-Token"]

    /// `taskDescription` of the upload tasks ``NtfyClient/publish(_:attachmentFile:filename:)`` starts; this
    /// delegate doesn't follow redirects for them.
    static let fileUploadMarker = "ntfy-swift.file-upload"

    /// `taskDescription` of the access token calls (create, update, delete) and the password change. Their bodies
    /// carry token values or passwords, and a 307 or 308 would send the body on to the new address, so this
    /// delegate doesn't follow redirects for them.
    static let noRedirectMarker = "ntfy-swift.no-redirect"

    /// Every header name removed on a cross-origin redirect.
    public let sensitiveHeaders: [String]

    public init(sensitiveHeaders: [String] = []) {
        var seen = Set<String>()
        self.sensitiveHeaders = (Self.credentialHeaders + sensitiveHeaders).filter { seen.insert($0.lowercased()).inserted }
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Not every Foundation sends the file again after a redirect (swift-corelibs-foundation drops the body), so
        // file uploads stop at the redirect instead of arriving empty.
        if task.taskDescription == Self.fileUploadMarker || task.taskDescription == Self.noRedirectMarker {
            return completionHandler(nil)
        }
        #if canImport(FoundationNetworking)
            var request = request
            // Apple platforms already resolve it this way, so leave their request alone.
            if let fixed = Self.resolvedRedirectURL(response), fixed != request.url { request.url = fixed }
        #endif
        completionHandler(
            redirected(request, original: task.originalRequest?.url ?? response.url, previous: task.currentRequest))
    }

    /// The target of a relative `Location`, resolved against the URL that sent the redirect as RFC 3986 says.
    /// swift-corelibs-foundation (Linux, Android) resolves it against the server root instead, which breaks a
    /// server behind a path prefix. Nil for a missing or absolute `Location`, which every platform gets right.
    static func resolvedRedirectURL(_ response: HTTPURLResponse) -> URL? {
        guard let location = response.value(forHTTPHeaderField: "Location"), !location.isEmpty, let base = response.url,
            let reference = URL(string: location), reference.scheme == nil
        else { return nil }
        return URL(string: location, relativeTo: base)?.absoluteURL
    }

    /// The request to follow when `previous` (first sent to `original`) is redirected to `request.url`. On a
    /// same-origin redirect the credential headers are copied back from `previous`, because Apple's `URLSession`
    /// drops `Authorization` on every redirect.
    public func redirected(_ request: URLRequest, original: URL?, previous: URLRequest?) -> URLRequest {
        var next = request
        if let original, let target = request.url, Origin(original).allowsCredentials(to: Origin(target)) {
            for name in sensitiveHeaders where next.value(forHTTPHeaderField: name) == nil {
                if let value = previous?.value(forHTTPHeaderField: name) { next.setValue(value, forHTTPHeaderField: name) }
            }
            return next
        }
        let names = Set(sensitiveHeaders.map { $0.lowercased() })
        for name in (request.allHTTPHeaderFields ?? [:]).keys where names.contains(name.lowercased()) {
            next.setValue(nil, forHTTPHeaderField: name)
        }
        return next
    }

    struct Origin: Equatable {
        var scheme: String?
        var host: String?
        var port: Int?

        init(_ url: URL) {
            let c = URLComponents(url: url, resolvingAgainstBaseURL: true)
            scheme = c?.scheme?.lowercased()
            host = c?.host.flatMap { $0.isEmpty ? nil : $0.lowercased() }
            port = c?.port ?? (scheme == "http" ? 80 : scheme == "https" ? 443 : nil)
        }

        func allowsCredentials(to b: Origin) -> Bool {
            guard scheme != nil, host != nil, b.scheme != nil, b.host != nil else { return false }
            if self == b { return true }
            return scheme == "http" && port == 80 && b.scheme == "https" && b.port == 443 && host == b.host
        }
    }
}
