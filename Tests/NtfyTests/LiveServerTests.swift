import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import Ntfy

/// Runs against scripts/test_server.py. Skipped unless TEST_SERVER is set to its first port's root, for example
/// `http://127.0.0.1:8091`. CI sets TEST_SERVER_REQUIRED so a missing server fails instead of skipping.
final class LiveServerTests: XCTestCase {
    private func server() throws -> String {
        let env = ProcessInfo.processInfo.environment
        guard let value = env["TEST_SERVER"], !value.isEmpty else {
            if env["TEST_SERVER_REQUIRED"] == "1" { XCTFail("TEST_SERVER must be set in CI") }
            throw XCTSkip("TEST_SERVER not set")
        }
        return value
    }

    private func topic() -> String { "t" + UUID().uuidString.prefix(8).lowercased() }

    private func echoed(_ prefix: String) async throws -> [String: String] {
        let c = try NtfyClient(
            baseURL: URL(string: try server() + prefix)!, auth: .token("tk_secret"),
            headers: ["X-Proxy-Key": "k", "Cookie": "c=1"])
        let events = try await c.poll(topic: "t1")
        let body = try XCTUnwrap(events.first?.message)
        return try JSONDecoder().decode([String: String].self, from: Data(body.utf8))
    }

    func testFileAttachmentIsSentFromDisk() async throws {
        let c = try NtfyClient(baseURL: URL(string: try server() + "/upload")!, auth: .token("tk_secret"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfy-up-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A few MB, bigger than any single read buffer, with a pattern that catches reordered or dropped chunks.
        var bytes = Data(count: 3 * 1024 * 1024 + 123)
        bytes.withUnsafeMutableBytes { p in
            for i in 0..<p.count { p[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 11) }
        }
        let file = dir.appendingPathComponent("clip.bin")
        try bytes.write(to: file)
        let sent = try await c.publish(Message(topic: topic(), message: "Clip ready", tags: ["movie_camera"]), attachmentFile: file)
        struct Info: Decodable {
            var size: Int
            var crc32: UInt32
            var headers: [String: String]
        }
        let info = try JSONDecoder().decode(Info.self, from: Data(try XCTUnwrap(sent.message).utf8))
        XCTAssertEqual(info.size, bytes.count)
        XCTAssertEqual(info.crc32, crc32(bytes))
        XCTAssertEqual(info.headers["x-filename"], "clip.bin")
        XCTAssertEqual(info.headers["x-message"], "Clip ready")
        XCTAssertEqual(info.headers["x-tags"], "movie_camera")
        XCTAssertEqual(info.headers["authorization"], "Bearer tk_secret")
        XCTAssertEqual(info.headers["content-type"], "application/octet-stream")
    }

    func testAccessTokenCallsDoNotFollowRedirects() async throws {
        for prefix in ["/cross-token", "/same-token"] {
            let c = try NtfyClient(baseURL: URL(string: try server() + prefix)!, auth: .token("tk_secret"))
            let calls: [(String, () async throws -> Void)] = [
                ("create", { _ = try await c.createAccessToken(label: "x") }),
                ("update", { _ = try await c.updateAccessToken("tk_other", label: "x") }),
                ("delete", { try await c.deleteAccessToken("tk_other") }),
            ]
            for (name, call) in calls {
                do {
                    try await call()
                    XCTFail("\(prefix) \(name): expected an error")
                } catch NtfyError.invalidResponse(let why) {
                    XCTAssertTrue(why.contains("307"), why)
                    XCTAssertTrue(why.contains("/v1/account/token"), why)
                }
            }
            do {
                try await c.changePassword(current: "old", new: "new")
                XCTFail("\(prefix) password: expected an error")
            } catch NtfyError.invalidResponse(let why) {
                XCTAssertTrue(why.contains("307"), why)
                XCTAssertTrue(why.contains("/v1/account/password"), why)
            }
        }
    }

    func testFileUploadDoesNotFollowRedirects() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ntfy-redir-\(UUID().uuidString).bin")
        try Data(count: 64 * 1024).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for prefix in ["/cross-upload", "/same-upload"] {
            let c = try NtfyClient(baseURL: URL(string: try server() + prefix)!, auth: .token("tk_secret"))
            do {
                try await c.publish(Message(topic: topic()), attachmentFile: file)
                XCTFail("\(prefix): expected an error")
            } catch NtfyError.invalidResponse(let why) {
                XCTAssertTrue(why.contains("307"), why)
                XCTAssertTrue(why.contains("/upload/"), why)
            }
        }
    }

    func testCrossOriginRedirectDropsCredentials() async throws {
        for prefix in ["/cross", "/cross-host"] {
            let h = try await echoed(prefix)
            XCTAssertEqual(h["x-served-by"], "b", prefix)
            XCTAssertNil(h["authorization"], prefix)
            XCTAssertNil(h["x-proxy-key"], prefix)
            XCTAssertNil(h["cookie"], prefix)
        }
    }

    func testSubscribeRedirectDropsCredentials() async throws {
        let c = try NtfyClient(
            baseURL: URL(string: try server() + "/cross")!, auth: .token("tk_secret"), headers: ["X-Proxy-Key": "k"])
        var body: String?
        for try await e in c.subscribe(topics: [topic()], options: SubscribeOptions(reconnect: false)) where e.isMessage {
            body = e.message
        }
        let h = try JSONDecoder().decode([String: String].self, from: Data(try XCTUnwrap(body).utf8))
        XCTAssertEqual(h["x-served-by"], "b")
        XCTAssertNil(h["authorization"])
        XCTAssertNil(h["x-proxy-key"])
    }

    func testKeepalivesHoldOffTheIdleTimeout() async throws {
        // Keepalives every 0.5 s for 4 s, then a message. A 2 s idle timeout must not fire in between.
        let c = try NtfyClient(baseURL: URL(string: try server() + "/stream/idle")!)
        var got: [String] = []
        let opts = SubscribeOptions(reconnect: false, idleTimeout: 2)
        for try await e in c.subscribe(topics: [topic()], options: opts) where e.isMessage {
            got.append(e.message ?? "")
            break
        }
        XCTAssertEqual(got, ["after keepalives"])
    }

    func testSameOriginRedirectKeepsCredentials() async throws {
        let h = try await echoed("/same")
        XCTAssertEqual(h["x-served-by"], "a")
        XCTAssertEqual(h["authorization"], "Bearer tk_secret")
        XCTAssertEqual(h["x-proxy-key"], "k")
    }

    func testRelativeRedirectBehindPathPrefix() async throws {
        // A relative Location resolves against the request URL, not the server root (Linux and Android used to
        // send this to /json2).
        let h = try await echoed("/sub")
        XCTAssertEqual(h["x-path"], "/sub/t1/json2")
        XCTAssertEqual(h["x-proxy-key"], "k")
        XCTAssertNotNil(h["authorization"])

        let c = try NtfyClient(baseURL: URL(string: try server() + "/sub")!)
        var body: String?
        for try await e in c.subscribe(topics: ["t2"], options: SubscribeOptions(reconnect: false)) where e.isMessage {
            body = e.message
        }
        let s = try JSONDecoder().decode([String: String].self, from: Data(try XCTUnwrap(body).utf8))
        XCTAssertEqual(s["x-path"], "/sub/t2/json2")
    }

    func testStreamDeliversLinesAsTheyArrive() async throws {
        let c = try NtfyClient(baseURL: URL(string: try server() + "/stream/live")!)
        let start = Date()
        var got: [Event] = []
        for try await e in c.subscribe(topics: [topic()], options: SubscribeOptions(reconnect: false)) {
            got.append(e)
            if got.count == 2 { break }
        }
        XCTAssertEqual(got.map(\.event), [.open, .message])
        XCTAssertEqual(got.last?.message, "first")
        // The server keeps the connection open for 20 s; we must have the message long before that.
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    func testReconnectResumesFromLastIDAndSkipsDuplicates() async throws {
        let c = try NtfyClient(baseURL: URL(string: try server() + "/stream/drop")!)
        var got: [String] = []
        let opts = SubscribeOptions(initialDelay: 0.05, maxDelay: 0.2)
        for try await e in c.subscribe(topics: [topic()], options: opts) {
            got.append(e.event == .open ? "open" : (e.message ?? ""))
            if e.message == "second" || e.message?.hasPrefix("since=") == true || got.count > 6 { break }
        }
        XCTAssertEqual(got, ["open", "first", "open", "second"])
    }

    func testSplitLinesAndUnterminatedLastLine() async throws {
        let c = try NtfyClient(baseURL: URL(string: try server() + "/stream/split")!)
        var got: [String] = []
        for try await e in c.subscribe(topics: [topic()], options: SubscribeOptions(reconnect: false)) {
            got.append(e.message ?? "")
        }
        XCTAssertEqual(got, ["split", "tail"])
    }

    func testAuthErrorEndsTheStream() async throws {
        let c = try NtfyClient(baseURL: URL(string: try server() + "/stream/auth")!)
        do {
            for try await _ in c.subscribe(topics: [topic()]) {}
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 401)
            guard case .server(_, 40101, _, _) = e else { return XCTFail("\(e)") }
        }
    }

    func testNonNtfyStreamEndsTheStream() async throws {
        let c = try NtfyClient(baseURL: URL(string: try server() + "/stream/garbage")!)
        do {
            for try await _ in c.subscribe(topics: [topic()]) {}
            XCTFail("expected an error")
        } catch let e as NtfyError {
            guard case .invalidResponse = e else { return XCTFail("\(e)") }
        }
    }

    func testCancellingTheConsumerStopsTheConnection() async throws {
        let c = try NtfyClient(baseURL: URL(string: try server() + "/stream/live")!)
        let t = topic()
        let task = Task {
            var n = 0
            for try await _ in c.subscribe(topics: [t]) { n += 1 }
            return n
        }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        task.cancel()
        let start = Date()
        let n = try await task.value
        XCTAssertEqual(n, 2)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    private func burst(_ buffering: SubscribeOptions.Buffering) async throws -> [String] {
        let c = try NtfyClient(baseURL: URL(string: try server() + "/stream/burst")!)
        let done = expectation(description: "stream finished")
        let stream = c.subscribe(
            topics: [topic()], since: nil, filter: Filter(), options: SubscribeOptions(reconnect: false, buffering: buffering),
            onFinish: { done.fulfill() })
        // Read nothing until the whole burst has gone into the buffer and the stream has finished.
        await fulfillment(of: [done], timeout: 20)
        var got: [String] = []
        for try await e in stream { got.append(e.event == .open ? "open" : (e.message ?? "")) }
        return got
    }

    func testBufferingKeepsNewestOrOldest() async throws {
        let all = try await burst(.unbounded)
        XCTAssertEqual(all.count, 51)
        let newest = try await burst(.newest(3))
        XCTAssertEqual(newest, ["47", "48", "49"])
        let oldest = try await burst(.oldest(3))
        XCTAssertEqual(oldest, ["open", "0", "1"])
    }
}

/// Plain CRC-32 (the zlib one), to compare an upload with what the test server received.
func crc32(_ data: Data) -> UInt32 {
    let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }
    var crc: UInt32 = 0xFFFF_FFFF
    for b in data { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
    return crc ^ 0xFFFF_FFFF
}
