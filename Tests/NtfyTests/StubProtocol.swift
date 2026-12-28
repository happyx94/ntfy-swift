import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import Ntfy

/// In-process fake server. Tests set a handler; every request is recorded.
final class StubProtocol: URLProtocol {
    struct Recorded: Sendable {
        var method: String
        var url: URL
        var headers: [String: String]
        var body: Data

        func header(_ name: String) -> String? {
            headers.first { $0.key.lowercased() == name.lowercased() }?.value
        }

        var query: [String: String] {
            var q: [String: String] = [:]
            for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { q[item.name] = item.value }
            return q
        }
    }

    typealias Handler = @Sendable (Recorded) -> (status: Int, body: Data)

    static let state = Locked<(handler: Handler?, requests: [Recorded])>((nil, []))

    /// Headers added to every response until the next ``reset(_:)``.
    static let responseHeaders = Locked<[String: String]>([:])

    static func reset(_ handler: @escaping Handler) {
        state.withLock { $0 = (handler, []) }
        responseHeaders.withLock { $0 = [:] }
    }

    static var requests: [Recorded] { state.withLock { $0.requests } }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let recorded = Recorded(
            method: request.httpMethod ?? "GET", url: url, headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody ?? Self.read(request.httpBodyStream))
        let handler = Self.state.withLock { s -> Handler? in
            s.requests.append(recorded)
            return s.handler
        }
        let (status, body) = handler?(recorded) ?? (404, Data())
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: Self.responseHeaders.withLock { $0 })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

func json(_ text: String) -> Data { Data(text.utf8) }

let publishedOK = json(#"{"id":"abc123","time":1700000000,"expires":1700043200,"event":"message","topic":"t1","message":"hi"}"#)

func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

// URLProtocol is marked not Sendable on Android, so claiming it there only earns a warning.
#if !os(Android)
    extension StubProtocol: @unchecked Sendable {}
#endif
