import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import Ntfy

final class ClientTests: XCTestCase {
    private func client(
        _ base: String = "https://ntfy.example.com", auth: NtfyClient.Auth = .none, headers: [String: String] = [:]
    ) throws -> NtfyClient {
        try NtfyClient(baseURL: URL(string: base)!, auth: auth, headers: headers, session: StubProtocol.session())
    }

    func testBaseURLErrorsNeverRepeatTheURL() {
        for bad in ["https://ntfy.example.com/?auth=hunter2", "ftp://u:hunter2@ntfy.example.com", "nvr:hunter2@ntfy", "https://ntfy.example.com/#hunter2"] {
            XCTAssertThrowsError(try NtfyClient(baseURL: URL(string: bad)!), bad) { error in
                XCTAssertFalse(String(describing: error).contains("hunter2"), "\(bad): \(error)")
                XCTAssertFalse(error.localizedDescription.contains("hunter2"), "\(bad): \(error.localizedDescription)")
            }
        }
    }

    func testPublishJSON() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        var m = Message(topic: "t1", message: "Disk low", title: "nas", priority: .high, tags: ["warning", "cd"])
        m.click = URL(string: "https://example.com/c")
        m.attach = URL(string: "https://example.com/f.jpg")
        m.filename = "f.jpg"
        m.icon = URL(string: "https://example.com/i.png")
        m.markdown = true
        m.actions = [
            .view(label: "Open", url: URL(string: "https://example.com")!, clear: true),
            .http(label: "Off", url: URL(string: "https://example.com/off")!, method: "PUT", headers: ["X-A": "1"], body: "{}"),
            .copy(label: "Copy", value: "123456"),
        ]
        m.delay = "30m"
        m.sequenceID = "seq-1"
        m.cache = false
        m.firebase = false
        let e = try await client(auth: .token("tk_x")).publish(m)
        XCTAssertEqual(e.id, "abc123")
        XCTAssertEqual(e.time, Date(timeIntervalSince1970: 1_700_000_000))

        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/")
        XCTAssertEqual(r.header("Authorization"), "Bearer tk_x")
        XCTAssertEqual(r.header("Content-Type"), "application/json")
        let o = object(r.body)
        XCTAssertEqual(o["topic"] as? String, "t1")
        XCTAssertEqual(o["message"] as? String, "Disk low")
        XCTAssertEqual(o["title"] as? String, "nas")
        XCTAssertEqual(o["priority"] as? Int, 4)
        XCTAssertEqual(o["tags"] as? [String], ["warning", "cd"])
        XCTAssertEqual(o["click"] as? String, "https://example.com/c")
        XCTAssertEqual(o["attach"] as? String, "https://example.com/f.jpg")
        XCTAssertEqual(o["filename"] as? String, "f.jpg")
        XCTAssertEqual(o["icon"] as? String, "https://example.com/i.png")
        XCTAssertEqual(o["markdown"] as? Bool, true)
        XCTAssertEqual(o["delay"] as? String, "30m")
        XCTAssertEqual(o["sequence_id"] as? String, "seq-1")
        XCTAssertEqual(o["cache"] as? String, "no")
        XCTAssertEqual(o["firebase"] as? String, "no")
        let actions = try XCTUnwrap(o["actions"] as? [[String: Any]])
        XCTAssertEqual(actions.count, 3)
        XCTAssertEqual(actions[0]["action"] as? String, "view")
        XCTAssertEqual(actions[0]["clear"] as? Bool, true)
        XCTAssertEqual(actions[1]["method"] as? String, "PUT")
        XCTAssertEqual(actions[1]["headers"] as? [String: String], ["X-A": "1"])
        XCTAssertNil(actions[1]["clear"])
        XCTAssertEqual(actions[2]["value"] as? String, "123456")
    }

    func testMinimalJSONOmitsDefaults() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        try await client().publish(topic: "t1", "hi")
        let o = object(try XCTUnwrap(StubProtocol.requests.first).body)
        XCTAssertEqual(Set(o.keys), ["topic", "message"])
    }

    func testPublishHeaders() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        var m = Message(topic: "t1", message: "line one\nline two", title: "Grüße 🎉", priority: .min, tags: ["a", "b"])
        m.actions = [.view(label: "Open", url: URL(string: "https://example.com")!)]
        m.markdown = true
        m.email = "ops@example.com"
        m.cache = false
        try await client(auth: .basic(username: "u", password: "p:w")).publish(m, mode: .headers)
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/t1")
        XCTAssertEqual(r.header("Authorization"), "Basic " + Data("u:p:w".utf8).base64EncodedString())
        XCTAssertEqual(String(decoding: r.body, as: UTF8.self), "line one\nline two")
        XCTAssertEqual(r.header("X-Title"), "=?UTF-8?B?" + Data("Grüße 🎉".utf8).base64EncodedString() + "?=")
        XCTAssertEqual(r.header("X-Priority"), "1")
        XCTAssertEqual(r.header("X-Tags"), "a,b")
        XCTAssertEqual(r.header("X-Markdown"), "yes")
        XCTAssertEqual(r.header("X-Email"), "ops@example.com")
        XCTAssertEqual(r.header("X-Cache"), "no")
        XCTAssertEqual(r.header("Content-Type"), "text/plain; charset=utf-8")
        XCTAssertNil(r.header("X-Firebase"))
        let actions = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(try XCTUnwrap(r.header("X-Actions")).utf8)) as? [[String: Any]])
        XCTAssertEqual(actions.first?["label"] as? String, "Open")
    }

    func testAttachmentUpload() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        let bytes = Data([0, 1, 2, 3, 255])
        try await client().publish(
            Message(topic: "t1", message: "Snapshot ready", tags: ["camera"]), attachment: bytes, filename: "snap.jpg")
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.method, "PUT")
        XCTAssertEqual(r.url.path, "/t1")
        XCTAssertEqual(r.body, bytes)
        XCTAssertEqual(r.header("X-Message"), "Snapshot ready")
        XCTAssertEqual(r.header("X-Filename"), "snap.jpg")
        XCTAssertEqual(r.header("X-Tags"), "camera")
    }

    func testAttachmentWithoutFilenameGetsOne() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        try await client().publish(Message(topic: "t1", message: "log"), attachment: Data("short text".utf8))
        XCTAssertEqual(StubProtocol.requests.first?.header("X-Filename"), "attachment")
    }

    func testFilenameWithoutAttachURLThrows() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        var m = Message(topic: "t1", message: "x")
        m.filename = "a.txt"
        for mode in [NtfyClient.PublishMode.json, .headers] {
            do {
                try await client().publish(m, mode: mode)
                XCTFail("expected an error")
            } catch NtfyError.invalidMessage {}
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testAttachmentAndAttachURLConflict() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        var m = Message(topic: "t1")
        m.attach = URL(string: "https://example.com/a")
        do {
            try await client().publish(m, attachment: Data([1]))
            XCTFail("expected an error")
        } catch let e as NtfyError {
            guard case .invalidMessage = e else { return XCTFail("\(e)") }
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfy-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // The stub never sees a file-backed body on Apple platforms, so these tests check headers and names only.
    // LiveServerTests.testFileAttachmentIsSentFromDisk checks the bytes that arrive.
    func testFileAttachmentHeadersAndName() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        let dir = try tempDir()
        let file = dir.appendingPathComponent("door.jpg")
        try Data([1, 2, 3]).write(to: file)
        var m = Message(topic: "t1", message: "Motion", tags: ["camera"])
        m.priority = .high
        try await client(auth: .token("tk_x")).publish(m, attachmentFile: file)
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.method, "PUT")
        XCTAssertEqual(r.url.path, "/t1")
        XCTAssertEqual(r.header("X-Filename"), "door.jpg")
        XCTAssertEqual(r.header("X-Message"), "Motion")
        XCTAssertEqual(r.header("X-Priority"), "4")
        XCTAssertEqual(r.header("Content-Type"), "application/octet-stream")
        XCTAssertEqual(r.header("Authorization"), "Bearer tk_x")

        // An explicit name wins, then message.filename, then the file's own name (a link keeps its name).
        let link = dir.appendingPathComponent("latest.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try await client().publish(Message(topic: "t1"), attachmentFile: link)
        try await client().publish(Message(topic: "t1"), attachmentFile: file, filename: "front.jpg")
        var named = Message(topic: "t1")
        named.filename = "m.jpg"
        try await client().publish(named, attachmentFile: file)
        XCTAssertEqual(StubProtocol.requests.dropFirst().map { $0.header("X-Filename") }, ["latest.jpg", "front.jpg", "m.jpg"])
    }

    func testFileAttachmentChecksTheFileFirst() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        let dir = try tempDir()
        let file = dir.appendingPathComponent("a.txt")
        try Data("x".utf8).write(to: file)
        let missing = dir.appendingPathComponent("missing.bin")
        let dangling = dir.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: missing)
        let dirLink = dir.appendingPathComponent("dir-link")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: dir)
        var withURL = Message(topic: "t1")
        withURL.attach = URL(string: "https://example.com/a")
        let web = URL(string: "https://example.com/a.txt")!
        let cases: [(Message, URL, NtfyError)] = [
            (Message(topic: "t1"), missing, .invalidMessage("no file at \(missing.path)")),
            (Message(topic: "t1"), dangling, .invalidMessage("no file at \(dangling.path)")),
            (Message(topic: "t1"), dir, .invalidMessage("\(dir.path) is not a regular file")),
            (Message(topic: "t1"), dirLink, .invalidMessage("\(dirLink.path) is not a regular file")),
            (Message(topic: "t1"), web, .invalidMessage("https://example.com/a.txt is not a file URL")),
            (withURL, file, .invalidMessage("a message can't have both an uploaded attachment and an attach URL")),
            (Message(topic: "bad topic"), file, .invalidTopic("bad topic")),
        ]
        for (m, url, expected) in cases {
            do {
                try await client().publish(m, attachmentFile: url)
                XCTFail("expected an error for \(url)")
            } catch let e as NtfyError {
                XCTAssertEqual(e, expected)
            }
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testUnreadableFileIsRejected() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        let file = try tempDir().appendingPathComponent("secret.bin")
        try Data([1]).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        // Root (the Linux CI container) can read it anyway; CI fails on skipped tests, so just stop here.
        if FileManager.default.isReadableFile(atPath: file.path) { return }
        do {
            try await client().publish(Message(topic: "t1"), attachmentFile: file)
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e, .invalidMessage("\(file.path) is not readable"))
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testFileAttachmentServerError() async throws {
        StubProtocol.reset { _ in (413, json(#"{"code":41301,"http":413,"error":"attachment too large"}"#)) }
        let file = try tempDir().appendingPathComponent("big.bin")
        try Data(count: 10).write(to: file)
        do {
            try await client().publish(Message(topic: "t1"), attachmentFile: file)
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 413)
            guard case .server(_, let code, _, _) = e else { return XCTFail("\(e)") }
            XCTAssertEqual(code, 41301)
        }
    }

    func testClearAndDelete() async throws {
        StubProtocol.reset { _ in (200, json("{}")) }
        let c = try client("https://example.com/ntfy/")
        try await c.clear(topic: "t1", sequenceID: "dl-1")
        try await c.delete(topic: "t1", sequenceID: "dl-1")
        let rs = StubProtocol.requests
        XCTAssertEqual(rs.map(\.method), ["PUT", "DELETE"])
        XCTAssertEqual(rs.map(\.url.path), ["/ntfy/t1/dl-1/clear", "/ntfy/t1/dl-1"])
    }

    func testInvalidNamesNeverReachTheServer() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        let c = try client()
        for bad in ["", "a/b", "../x", "with space", String(repeating: "a", count: 65), "ümlaut", "a?b"] {
            do {
                try await c.publish(topic: bad, "x")
                XCTFail("accepted \(bad)")
            } catch NtfyError.invalidTopic {}
        }
        do {
            try await c.publish(Message(topic: "ok", sequenceID: "a/b"))
            XCTFail("accepted bad sequence id")
        } catch NtfyError.invalidTopic {}
        do {
            _ = try await c.poll(topics: [])
            XCTFail("accepted no topics")
        } catch NtfyError.invalidTopic {}
        XCTAssertTrue(StubProtocol.requests.isEmpty)
        XCTAssertTrue(validName(String(repeating: "a", count: 64)))
        XCTAssertTrue(validName("A-z_09"))
    }

    func testPollQueryAndParsing() async throws {
        let body = """
            {"id":"o1","time":1700000000,"event":"open","topic":"a,b"}
            {"id":"m1","time":1700000001,"expires":1700043201,"event":"message","topic":"a","title":"T","message":"one","tags":["x"],"priority":5,"click":"https://example.com","content_type":"text/markdown","actions":[{"id":"q","action":"view","label":"Open","url":"https://example.com/v","clear":true},{"action":"future","label":"F","foo":"bar"}],"attachment":{"name":"f.txt","url":"https://ntfy.example.com/file/m1.txt","type":"text/plain","size":12,"expires":1700010000}}

            {"id":"m2","time":1700000002,"event":"message_clear","topic":"b","sequence_id":"s1"}

            """
        StubProtocol.reset { _ in (200, json(body)) }
        let events = try await client().poll(
            topics: ["a", "b"], since: .id("m0"), scheduled: true,
            filter: Filter(message: "a;b&c=d", title: "a+b c", priorities: [.high, .max], tags: ["x", "y"]))
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.url.path, "/a,b/json")
        let q = r.query
        XCTAssertEqual(q["poll"], "1")
        XCTAssertEqual(q["since"], "m0")
        XCTAssertEqual(q["scheduled"], "1")
        XCTAssertEqual(q["title"], "a+b c")
        XCTAssertTrue(r.url.absoluteString.contains("title=a%2Bb%20c"), r.url.absoluteString)
        // Go drops query pairs that contain a raw ';'.
        XCTAssertTrue(r.url.absoluteString.contains("message=a%3Bb%26c%3Dd"), r.url.absoluteString)
        XCTAssertEqual(q["message"], "a;b&c=d")
        XCTAssertEqual(q["priority"], "4,5")
        XCTAssertEqual(q["tags"], "x,y")

        XCTAssertEqual(events.map(\.id), ["m1", "m2"])
        let m = events[0]
        XCTAssertTrue(m.isMessage)
        XCTAssertTrue(m.isMarkdown)
        XCTAssertEqual(m.priority, .max)
        XCTAssertEqual(m.priority, .urgent)
        XCTAssertEqual(m.tags, ["x"])
        XCTAssertEqual(m.click?.absoluteString, "https://example.com")
        XCTAssertEqual(m.expires, Date(timeIntervalSince1970: 1_700_043_201))
        XCTAssertEqual(m.actions.first, .view(label: "Open", url: URL(string: "https://example.com/v")!, clear: true))
        XCTAssertEqual(m.actions.last, .other(type: "future", label: "F", fields: ["foo": "bar"]))
        XCTAssertEqual(m.attachment?.name, "f.txt")
        XCTAssertEqual(m.attachment?.size, 12)
        XCTAssertEqual(m.attachment?.type, "text/plain")
        XCTAssertEqual(events[1].event, .messageClear)
        XCTAssertEqual(events[1].sequenceID, "s1")
    }

    func testServerErrors() async throws {
        StubProtocol.reset { _ in
            (403, json(#"{"code":40301,"http":403,"error":"forbidden","link":"https://ntfy.sh/docs/publish/#authentication"}"#))
        }
        do {
            try await client().publish(topic: "t1", "x")
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e, .server(status: 403, code: 40301, message: "forbidden", link: "https://ntfy.sh/docs/publish/#authentication"))
            XCTAssertFalse(e.isTransient)
            XCTAssertEqual(e.localizedDescription, "ntfy server error 403 (40301): forbidden")
        }
        StubProtocol.reset { _ in (502, json("<html><body>Bad gateway</body></html>")) }
        do {
            try await client().publish(topic: "t1", "x")
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 502)
            XCTAssertTrue(e.isTransient)
            guard case .server(_, nil, let msg, nil) = e else { return XCTFail("\(e)") }
            XCTAssertTrue(msg.contains("Bad gateway"))
        }
        StubProtocol.reset { _ in (200, json("not json")) }
        do {
            try await client().publish(topic: "t1", "x")
            XCTFail("expected an error")
        } catch let e as NtfyError {
            guard case .invalidResponse = e else { return XCTFail("\(e)") }
        }
    }

    func testExtraHeadersAndBaseURLChecks() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        try await client(headers: ["X-Proxy-Key": "k"]).publish(topic: "t1", "x")
        XCTAssertEqual(StubProtocol.requests.first?.header("X-Proxy-Key"), "k")
        XCTAssertNil(StubProtocol.requests.first?.header("Authorization"))
        for bad in ["ftp://example.com", "https://example.com/?a=1", "https://example.com/#x", "file:///tmp"] {
            XCTAssertThrowsError(try NtfyClient(baseURL: URL(string: bad)!), bad)
        }
        XCTAssertEqual(try NtfyClient().baseURL.absoluteString, "https://ntfy.sh")
        XCTAssertThrowsError(try NtfyClient(baseURL: URL(string: "https://u:p@example.com")!)) { e in
            XCTAssertFalse("\(e)".contains(":p@"), "\(e)")
        }
    }

    func testCredentialsAreCheckedAndRedacted() throws {
        let base = URL(string: "https://example.com")!
        let bad: [NtfyClient.Auth] = [
            .token("a\r\nX-Evil: 1"), .token(""), .basic(username: "a:b", password: "p"),
            .basic(username: "u", password: "p\n"),
        ]
        for auth in bad {
            XCTAssertThrowsError(try NtfyClient(baseURL: base, auth: auth)) { e in
                XCTAssertEqual(e as? NtfyError, .invalidHeader("Authorization"))
            }
        }
        XCTAssertThrowsError(try NtfyClient(baseURL: base, headers: ["X-A": "1\r\nX-B: 2"]))
        XCTAssertThrowsError(try NtfyClient(baseURL: base, headers: ["X-A\n": "1"]))
        let c = try NtfyClient(baseURL: base, auth: .token("tk_hidden"))
        var dumped = ""
        dump(c.auth, to: &dumped)
        for text in ["\(c.auth)", String(reflecting: c.auth), dumped] {
            XCTAssertFalse(text.contains("tk_hidden"), text)
        }
        XCTAssertFalse("\(NtfyClient.Auth.basic(username: "u", password: "pw_hidden"))".contains("pw_hidden"))
    }

    func testPublishingUnknownActionThrows() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        var m = Message(topic: "t1")
        m.actions = [.other(type: "x", label: "X", fields: [:])]
        do {
            try await client().publish(m)
            XCTFail("expected an error")
        } catch NtfyError.invalidMessage {}
    }
}

final class HelperTests: XCTestCase {
    func testHeaderValue() {
        XCTAssertEqual(headerValue("plain ascii"), "plain ascii")
        XCTAssertEqual(headerValue("é"), "=?UTF-8?B?w6k=?=")
        XCTAssertEqual(headerValue("a\nb"), "=?UTF-8?B?" + Data("a\nb".utf8).base64EncodedString() + "?=")
        // Text that looks like an encoded word is encoded so the server doesn't decode it.
        XCTAssertEqual(headerValue("tag1,=?UTF-8?B?Zm9v?="), "=?UTF-8?B?" + Data("tag1,=?UTF-8?B?Zm9v?=".utf8).base64EncodedString() + "?=")
        XCTAssertEqual(headerValue("=?x?="), "=?UTF-8?B?" + Data("=?x?=".utf8).base64EncodedString() + "?=")
    }

    func testSinceValues() {
        XCTAssertEqual(Since.all.value, "all")
        XCTAssertEqual(Since.latest.value, "latest")
        XCTAssertEqual(Since.id("abc").value, "abc")
        XCTAssertEqual(Since.date(Date(timeIntervalSince1970: 1_700_000_000.9)).value, "1700000000")
        XCTAssertEqual(Since.duration(90).value, "90s")
        XCTAssertEqual(Since.duration(0.2).value, "1s")
    }

    func testSubscriptionStateResumesAndDedupes() throws {
        func ev(_ id: String, _ type: String, time: Int = 100, cached: Bool = true) throws -> Event {
            let exp = cached ? #","expires":99999"# : ""
            return try JSONDecoder().decode(
                Event.self, from: json(#"{"id":"\#(id)","time":\#(time)\#(exp),"event":"\#(type)","topic":"t"}"#))
        }
        var s = SubscriptionState(cursor: nil)
        XCTAssertNotNil(s.accept(try ev("o1", "open", time: 42), includeKeepalives: false))
        XCTAssertEqual(s.cursor, .date(Date(timeIntervalSince1970: 42)))
        XCTAssertNil(s.accept(try ev("k1", "keepalive"), includeKeepalives: false))
        XCTAssertNotNil(s.accept(try ev("k2", "keepalive"), includeKeepalives: true))
        XCTAssertNotNil(s.accept(try ev("m1", "message"), includeKeepalives: false))
        XCTAssertEqual(s.cursor, .id("m1"))
        XCTAssertNotNil(s.accept(try ev("o2", "open", time: 99), includeKeepalives: false))
        XCTAssertEqual(s.cursor, .id("m1"), "a later open must not move the cursor back")
        XCTAssertNil(s.accept(try ev("m1", "message"), includeKeepalives: false), "duplicate after reconnect")
        XCTAssertNotNil(s.accept(try ev("m2", "message_delete"), includeKeepalives: false))
        XCTAssertEqual(s.cursor, .id("m2"))
        // A message sent with cache off isn't in the server's cache, so resume by time instead.
        XCTAssertNotNil(s.accept(try ev("m3", "message", time: 120, cached: false), includeKeepalives: false))
        XCTAssertEqual(s.cursor, .date(Date(timeIntervalSince1970: 120)))
    }

    func testLenientEventDecoding() throws {
        let e = try JSONDecoder().decode(Event.self, from: json(#"{"time":5,"event":"something_new","topic":"t"}"#))
        XCTAssertEqual(e.id, "")
        XCTAssertEqual(e.event, .unknown("something_new"))
        XCTAssertThrowsError(try StreamDelegate.parse(Data("<html>".utf8)[...]))
    }

    func testRedirectOrigins() {
        typealias O = CredentialStrippingRedirectDelegate.Origin
        let u = { (s: String) in O(URL(string: s)!) }
        XCTAssertTrue(u("https://a.example").allowsCredentials(to: u("https://a.example:443/x")))
        XCTAssertTrue(u("http://a.example").allowsCredentials(to: u("https://a.example")))
        XCTAssertFalse(u("https://a.example").allowsCredentials(to: u("http://a.example")))
        XCTAssertFalse(u("https://a.example").allowsCredentials(to: u("https://b.example")))
        XCTAssertFalse(u("https://a.example").allowsCredentials(to: u("https://a.example:8443")))
    }

    func testRedirectDelegateStripsAndRestores() {
        let d = CredentialStrippingRedirectDelegate(sensitiveHeaders: ["X-Proxy-Key"])
        var prev = URLRequest(url: URL(string: "https://a.example/t/json")!)
        prev.setValue("Bearer x", forHTTPHeaderField: "Authorization")
        prev.setValue("k", forHTTPHeaderField: "X-Proxy-Key")
        var away = prev
        away.url = URL(string: "https://evil.example/t/json")
        let stripped = d.redirected(away, original: prev.url, previous: prev)
        XCTAssertNil(stripped.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(stripped.value(forHTTPHeaderField: "x-proxy-key"))
        var same = URLRequest(url: URL(string: "https://a.example/other")!)
        same.setValue(nil, forHTTPHeaderField: "Authorization")
        let kept = d.redirected(same, original: prev.url, previous: prev)
        XCTAssertEqual(kept.value(forHTTPHeaderField: "Authorization"), "Bearer x")
        XCTAssertEqual(kept.value(forHTTPHeaderField: "X-Proxy-Key"), "k")
    }
}
