import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

import Ntfy

/// Runs against a real ntfy server. Skipped unless NTFY_URL is set; CI sets NTFY_REQUIRED so a missing server
/// fails. The auth tests also need NTFY_PROTECTED_TOPIC (deny-all for anonymous users), NTFY_USER, NTFY_PASS and
/// NTFY_TOKEN for a user with read-write access to it. The server needs attachments enabled.
final class IntegrationTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    private func base() throws -> URL {
        guard let value = env["NTFY_URL"], !value.isEmpty, let url = URL(string: value) else {
            if env["NTFY_REQUIRED"] == "1" { XCTFail("NTFY_URL must be set in CI") }
            throw XCTSkip("NTFY_URL not set")
        }
        return url
    }

    private func client(_ auth: NtfyClient.Auth = .none) throws -> NtfyClient {
        try NtfyClient(baseURL: try base(), auth: auth)
    }

    private func topic() -> String { "it-" + UUID().uuidString.prefix(12).lowercased() }

    func testPublishJSONAndPoll() async throws {
        let c = try client()
        let t = topic()
        var m = Message(topic: t, message: "**Disk** low", title: "nas01", priority: .high, tags: ["warning", "cd"])
        m.click = URL(string: "https://example.com/c")
        m.markdown = true
        m.actions = [
            .view(label: "Open", url: URL(string: "https://example.com/v")!, clear: true),
            .http(label: "Ack", url: URL(string: "https://example.com/ack")!, method: "PUT", headers: ["X-A": "1"], body: "ok"),
        ]
        let sent = try await c.publish(m)
        XCTAssertEqual(sent.event, .message)
        XCTAssertEqual(sent.topic, t)
        XCTAssertNotNil(sent.expires)

        let got = try await c.poll(topic: t)
        XCTAssertEqual(got.count, 1)
        let e = try XCTUnwrap(got.first)
        XCTAssertEqual(e.id, sent.id)
        XCTAssertEqual(e.message, "**Disk** low")
        XCTAssertEqual(e.title, "nas01")
        XCTAssertEqual(e.priority, .high)
        XCTAssertEqual(e.tags, ["warning", "cd"])
        XCTAssertEqual(e.click?.absoluteString, "https://example.com/c")
        XCTAssertTrue(e.isMarkdown)
        XCTAssertEqual(e.actions.count, 2)
        XCTAssertEqual(e.actions.first, .view(label: "Open", url: URL(string: "https://example.com/v")!, clear: true))
        XCTAssertEqual(
            e.actions.last,
            .http(label: "Ack", url: URL(string: "https://example.com/ack")!, method: "PUT", headers: ["X-A": "1"], body: "ok"))
    }

    func testPublishHeadersWithUnicodeAndNewlines() async throws {
        let c = try client()
        let t = topic()
        let title = "Grüße aus Zürich, 東京 🎉"
        var m = Message(topic: t, message: "line one\nline two ✓", title: title, priority: .min, tags: ["tada"])
        m.actions = [.copy(label: "Kopieren ✂", value: "123456")]
        let sent = try await c.publish(m, mode: .headers)
        XCTAssertEqual(sent.title, title)
        let polled = try await c.poll(topic: t, since: .all)
        let e = try XCTUnwrap(polled.first)
        XCTAssertEqual(e.title, title)
        XCTAssertEqual(e.message, "line one\nline two ✓")
        XCTAssertEqual(e.priority, .min)
        XCTAssertEqual(e.actions, [.copy(label: "Kopieren ✂", value: "123456")])
    }

    func testAttachmentUploadAndDownload() async throws {
        let c = try client()
        let t = topic()
        let bytes = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let sent = try await c.publish(
            Message(topic: t, message: "Snapshot ✓", tags: ["camera"]), attachment: bytes, filename: "snap.bin")
        XCTAssertEqual(sent.message, "Snapshot ✓")
        let a = try XCTUnwrap(sent.attachment)
        XCTAssertEqual(a.name, "snap.bin")
        XCTAssertEqual(a.size, 3000)
        XCTAssertNotNil(a.expires)
        let (data, response) = try await download(try XCTUnwrap(a.url))
        XCTAssertEqual(response, 200)
        XCTAssertEqual(data, bytes)
    }

    func testTextAttachmentWithoutFilenameStaysAFile() async throws {
        let c = try client()
        let sent = try await c.publish(Message(topic: topic(), message: "see file"), attachment: Data("short log line".utf8))
        XCTAssertEqual(sent.message, "see file")
        XCTAssertEqual(sent.attachment?.name, "attachment")
    }

    func testSubscribeGetsLiveMessages() async throws {
        let c = try client()
        let t = topic()
        let ready = expectation(description: "open")
        let readyBox = Box(ready)
        let reader = Task { () -> [String] in
            var got: [String] = []
            for try await e in c.subscribe(topic: t) {
                if e.event == .open { readyBox.fulfillOnce() }
                if e.isMessage {
                    got.append(e.message ?? "")
                    if got.count == 2 { break }
                }
            }
            return got
        }
        await fulfillment(of: [ready], timeout: 15)
        try await c.publish(topic: t, "one")
        try await c.publish(Message(topic: t, message: "two"), mode: .headers)
        let got = try await withTimeout(20) { try await reader.value }
        XCTAssertEqual(got, ["one", "two"])
    }

    func testSubscribeSinceReplaysCache() async throws {
        let c = try client()
        let t = topic()
        let first = try await c.publish(topic: t, "old")
        try await c.publish(topic: t, "new")
        let got = try await withTimeout(20) { () -> [String] in
            var got: [String] = []
            for try await e in c.subscribe(topics: [t], since: .id(first.id)) where e.isMessage {
                got.append(e.message ?? "")
                break
            }
            return got
        }
        XCTAssertEqual(got, ["new"])
    }

    func testFiltersAndCacheOff() async throws {
        let c = try client()
        let t = topic()
        try await c.publish(Message(topic: t, message: "low", priority: .low, tags: ["a"]))
        try await c.publish(Message(topic: t, message: "high", priority: .high, tags: ["a", "b"]))
        let hi = try await c.poll(topics: [t], filter: Filter(priorities: [.high, .max]))
        XCTAssertEqual(hi.map { $0.message ?? "" }, ["high"])
        let tagged = try await c.poll(topics: [t], filter: Filter(tags: ["a", "b"]))
        XCTAssertEqual(tagged.map { $0.message ?? "" }, ["high"])

        let uncached = try await c.publish(Message(topic: t, message: "gone", cache: false))
        XCTAssertNil(uncached.expires)
        let all = try await c.poll(topic: t)
        XCTAssertFalse(all.contains { $0.message == "gone" })
    }

    func testSequenceUpdateClearAndDelete() async throws {
        let c = try client()
        let t = topic()
        try await c.publish(Message(topic: t, message: "10%", sequenceID: "dl-1"))
        let update = try await c.publish(Message(topic: t, message: "60%", sequenceID: "dl-1"))
        XCTAssertEqual(update.sequenceID, "dl-1")
        try await c.clear(topic: t, sequenceID: "dl-1")
        try await c.delete(topic: t, sequenceID: "dl-1")
        let kinds = try await c.poll(topic: t).map(\.event)
        XCTAssertEqual(kinds, [.message, .message, .messageClear, .messageDelete])
    }

    func testScheduledMessages() async throws {
        let c = try client()
        let t = topic()
        try await c.publish(Message(topic: t, message: "later", delay: "1h"))
        let now = try await c.poll(topic: t)
        XCTAssertTrue(now.isEmpty)
        let scheduled = try await c.poll(topics: [t], scheduled: true)
        XCTAssertEqual(scheduled.map { $0.message ?? "" }, ["later"])
    }

    func testErrors() async throws {
        let c = try client()
        do {
            try await c.publish(Message(topic: topic(), message: "x", delay: "not a time"))
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 400)
            guard case .server(_, let code?, _, _) = e else { return XCTFail("\(e)") }
            XCTAssertEqual(code / 100, 400)
        }
    }

    func testStoredEventsDecodeBackTheSame() async throws {
        let c = try client()
        let t = topic()
        var m = Message(topic: t, message: "stored", title: "a", priority: .low, tags: ["x"])
        m.attach = URL(string: "https://example.com/f.txt")
        m.actions = [.copy(label: "Copy", value: "42")]
        m.sequenceID = "s1"
        _ = try await c.publish(m)
        _ = try await c.publish(Message(topic: t, message: "file"), attachment: Data("file body".utf8), filename: "notes.txt")
        let got = try await c.poll(topic: t)
        XCTAssertEqual(got.count, 2)
        let data = try JSONEncoder().encode(got)
        XCTAssertEqual(try JSONDecoder().decode([Event].self, from: data), got)
        XCTAssertNotNil(got.last?.attachment?.size, "uploaded files carry size and expiry")
    }

    func testAuth() async throws {
        guard let protected = env["NTFY_PROTECTED_TOPIC"], let user = env["NTFY_USER"], let pass = env["NTFY_PASS"],
            let token = env["NTFY_TOKEN"]
        else {
            if env["NTFY_REQUIRED"] == "1" { XCTFail("auth settings must be set in CI") }
            throw XCTSkip("auth settings not set")
        }
        do {
            try await client().publish(topic: protected, "anon")
            XCTFail("anonymous publish should fail")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 403)
            guard case .server(_, 40301, _, _) = e else { return XCTFail("\(e)") }
        }
        do {
            try await client(.token("tk_doesnotexist0000000000000000")).publish(topic: protected, "bad")
            XCTFail("bad token should fail")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 401)
        }
        try await client(.token(token)).publish(topic: protected, "with token")
        try await client(.basic(username: user, password: pass)).publish(topic: protected, "with password")
        let got = try await client(.token(token)).poll(topic: protected, since: .duration(300)).map { $0.message ?? "" }
        XCTAssertTrue(got.contains("with token"))
        XCTAssertTrue(got.contains("with password"))
        do {
            for try await _ in try client().subscribe(topic: protected) {}
            XCTFail("anonymous subscribe should fail")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 403)
        }
    }

    private func download(_ url: URL) async throws -> (Data, Int) {
        try await withCheckedThrowingContinuation { c in
            URLSession.shared.dataTask(with: url) { data, response, error in
                if let error { return c.resume(throwing: error) }
                c.resume(returning: (data ?? Data(), (response as? HTTPURLResponse)?.statusCode ?? 0))
            }.resume()
        }
    }
}

final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let expectation: XCTestExpectation

    init(_ e: XCTestExpectation) { expectation = e }

    func fulfillOnce() {
        lock.lock()
        defer { lock.unlock() }
        if !done {
            done = true
            expectation.fulfill()
        }
    }
}

struct TimedOut: Error {}

func withTimeout<T: Sendable>(_ seconds: Double, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await body() }
        g.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw TimedOut()
        }
        let first = try await g.next()!
        g.cancelAll()
        return first
    }
}
