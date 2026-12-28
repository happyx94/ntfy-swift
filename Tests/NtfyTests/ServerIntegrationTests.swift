import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

import Ntfy

/// Server status calls and UnifiedPush publishing against a real ntfy server. Needs NTFY_URL; the admin test also
/// needs NTFY_ADMIN_USER and NTFY_ADMIN_PASS (see scripts/start_ntfy.sh).
final class ServerIntegrationTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    private func client(_ auth: NtfyClient.Auth = .none) throws -> NtfyClient {
        guard let value = env["NTFY_URL"], !value.isEmpty, let url = URL(string: value) else {
            if env["NTFY_REQUIRED"] == "1" { XCTFail("NTFY_URL must be set in CI") }
            throw XCTSkip("NTFY_URL not set")
        }
        return try NtfyClient(baseURL: url, auth: auth)
    }

    private func topic() -> String { "it-" + UUID().uuidString.prefix(12).lowercased() }

    func testHealthAndReadiness() async throws {
        let c = try client()
        let h = try await c.health()
        XCTAssertTrue(h.healthy)
        XCTAssertEqual(h.role, "active")
        let r = try await c.readiness()
        XCTAssertTrue(r.ready)
        XCTAssertFalse(r.draining)
    }

    func testStatsCountPublishedMessages() async throws {
        let c = try client()
        let before = try await c.stats()
        try await c.publish(Message(topic: topic(), message: "counted"))
        // The counter only goes up, and other tests may publish at the same time, so check it moved at least by one.
        let after = try await c.stats()
        XCTAssertGreaterThanOrEqual(after.messages, before.messages + 1)
    }

    func testServerVersionNeedsAdmin() async throws {
        guard let user = env["NTFY_ADMIN_USER"], let pass = env["NTFY_ADMIN_PASS"] else {
            if env["NTFY_REQUIRED"] == "1" { XCTFail("admin settings must be set in CI") }
            throw XCTSkip("admin settings not set")
        }
        let v = try await client(.basic(username: user, password: pass)).serverVersion()
        if let expected = env["NTFY_VERSION"] {
            XCTAssertTrue(v.version.contains(expected), "\(v.version)")
        } else {
            XCTAssertFalse(v.version.isEmpty)
        }
        do {
            _ = try await client().serverVersion()
            XCTFail("anonymous version call should fail")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 401, "\(e)")
        }
    }

    func testUnifiedPushBinaryAndTextRoundTrip() async throws {
        let c = try client()
        let t = topic()
        let binary = Data([0x00, 0xFF, 0x10, 0x80, 0x7F, 0xC3])
        let sent = try await c.publishUnifiedPush(topic: t, body: binary)
        XCTAssertEqual(sent.encoding, "base64")
        XCTAssertEqual(sent.messageData, binary)

        let text = "  keep my spaces  "
        let sentText = try await c.publishUnifiedPush(topic: t, body: Data(text.utf8))
        XCTAssertNil(sentText.encoding)
        XCTAssertEqual(sentText.message, text, "UnifiedPush bodies are not trimmed")

        let result = try await c.pollResult(topics: [t])
        XCTAssertFalse(result.truncated)
        XCTAssertEqual(result.events.map(\.id), [sent.id, sentText.id])
        XCTAssertEqual(result.events.first?.messageData, binary)
        XCTAssertEqual(result.events.last?.messageData, Data(text.utf8))
    }
}
