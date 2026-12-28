import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import Ntfy

final class ServerTests: XCTestCase {
    private func client(auth: NtfyClient.Auth = .none) throws -> NtfyClient {
        try NtfyClient(baseURL: URL(string: "https://ntfy.example.com/sub")!, auth: auth, session: StubProtocol.session())
    }

    func testHealthAndReadiness() async throws {
        StubProtocol.reset { r in
            switch r.url.path {
            case "/sub/v1/health": return (200, json(#"{"healthy":true,"role":"active"}"#))
            case "/sub/v1/ready": return (200, json(#"{"ready":true,"role":"active"}"#))
            default: return (404, Data())
            }
        }
        let c = try client()
        let h = try await c.health()
        XCTAssertEqual(h, ServerHealth(healthy: true, role: "active"))
        let r = try await c.readiness()
        XCTAssertEqual(r, ServerReadiness(ready: true, role: "active", draining: false))
        XCTAssertEqual(StubProtocol.requests.map(\.method), ["GET", "GET"])
    }

    func testUnhealthyAndDrainingAreAnswersNotErrors() async throws {
        StubProtocol.reset { r in
            r.url.path.hasSuffix("/health")
                ? (503, json(#"{"healthy":false,"role":"passive"}"#))
                : (503, json(#"{"ready":false,"role":"passive","draining":true}"#))
        }
        let c = try client()
        let h = try await c.health()
        XCTAssertFalse(h.healthy)
        XCTAssertEqual(h.role, "passive")
        let r = try await c.readiness()
        XCTAssertEqual(r, ServerReadiness(ready: false, role: "passive", draining: true))
    }

    func testOldServerHealthHasNoRole() async throws {
        StubProtocol.reset { _ in (200, json(#"{"healthy":true}"#)) }
        let h = try await client().health()
        XCTAssertEqual(h, ServerHealth(healthy: true))
    }

    func testStatusErrors() async throws {
        // A 503 from a proxy, not ntfy, and an old server without /v1/ready.
        StubProtocol.reset { r in
            r.url.path.hasSuffix("/health") ? (503, json("Service Unavailable")) : (404, json(#"{"code":40401,"http":404,"error":"page not found"}"#))
        }
        let c = try client()
        do {
            _ = try await c.health()
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 503)
        }
        do {
            _ = try await c.readiness()
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 404)
            guard case .server(_, let code, _, _) = e else { return XCTFail("\(e)") }
            XCTAssertEqual(code, 40401)
        }
    }

    func testStatsAndVersion() async throws {
        StubProtocol.reset { r in
            switch r.url.path {
            case "/sub/v1/stats": return (200, json(#"{"messages":1234,"messages_rate":0.5}"#))
            case "/sub/v1/version":
                return (200, json(#"{"version":"2.39.0","commit":"abc1234","date":"2026-12-22T22:00:00Z"}"#))
            default: return (404, Data())
            }
        }
        let c = try client(auth: .basic(username: "admin", password: "pw"))
        let s = try await c.stats()
        XCTAssertEqual(s, ServerStats(messages: 1234, messagesRate: 0.5))
        let v = try await c.serverVersion()
        XCTAssertEqual(v, ServerVersion(version: "2.39.0", commit: "abc1234", date: "2026-12-22T22:00:00Z"))
        XCTAssertEqual(StubProtocol.requests.last?.header("Authorization"), "Basic YWRtaW46cHc=")
    }

    func testVersionNeedsAdmin() async throws {
        StubProtocol.reset { _ in (401, json(#"{"code":40101,"http":401,"error":"unauthorized"}"#)) }
        do {
            _ = try await client().serverVersion()
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 401)
        }
    }

    func testPollResultReadsTruncation() async throws {
        let line = #"{"id":"m1","time":1700000000,"event":"message","topic":"t1","message":"hi"}"#
        StubProtocol.reset { _ in (200, json(line + "\n")) }
        StubProtocol.responseHeaders.withLock { $0 = ["X-Messages-Truncated": "1"] }
        let c = try client()
        let r = try await c.pollResult(topics: ["t1"], since: .all)
        XCTAssertTrue(r.truncated)
        XCTAssertEqual(r.events.map(\.id), ["m1"])
        XCTAssertEqual(StubProtocol.requests.first?.query["poll"], "1")

        StubProtocol.reset { _ in (200, json(line + "\n")) }
        let plain = try await c.pollResult(topics: ["t1"])
        XCTAssertFalse(plain.truncated)
        let events = try await c.poll(topics: ["t1"])
        XCTAssertEqual(events, plain.events)
    }

    func testPublishUnifiedPush() async throws {
        let reply = #"{"id":"u1","time":1700000000,"event":"message","topic":"upabc","message":"AAEC/w==","encoding":"base64"}"#
        StubProtocol.reset { _ in (200, json(reply)) }
        let body = Data([0x00, 0x01, 0x02, 0xFF])
        let e = try await client().publishUnifiedPush(topic: "upabc", body: body)
        XCTAssertEqual(e.encoding, "base64")
        XCTAssertEqual(e.messageData, body)

        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.path, "/sub/upabc")
        XCTAssertEqual(r.header("X-UnifiedPush"), "1")
        XCTAssertEqual(r.header("Content-Type"), "application/octet-stream")
        XCTAssertEqual(r.body, body)
    }

    func testPublishUnifiedPushChecksInput() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        let c = try client()
        do {
            _ = try await c.publishUnifiedPush(topic: "up1", body: Data())
            XCTFail("expected an error")
        } catch NtfyError.invalidMessage {}
        do {
            _ = try await c.publishUnifiedPush(topic: "bad/topic", body: Data([1]))
            XCTFail("expected an error")
        } catch NtfyError.invalidTopic {}
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testEventEncodingAndPollIDRoundTrip() throws {
        let text = #"{"id":"p1","time":1700000000,"event":"poll_request","topic":"t1","poll_id":"m9","encoding":"base64","message":"aGk="}"#
        let e = try JSONDecoder().decode(Event.self, from: json(text))
        XCTAssertEqual(e.event, .pollRequest)
        XCTAssertEqual(e.pollID, "m9")
        XCTAssertEqual(e.messageData, Data("hi".utf8))
        let back = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(e))
        XCTAssertEqual(back, e)

        let plain = Event(id: "x", time: Date(timeIntervalSince1970: 1), topic: "t", message: "héllo")
        XCTAssertEqual(plain.messageData, Data("héllo".utf8))
        XCTAssertNil(Event(id: "x", time: Date(), topic: "t").messageData)
        var bad = plain
        bad.encoding = "base64"
        bad.message = "%%%"
        XCTAssertNil(bad.messageData)
    }
}
