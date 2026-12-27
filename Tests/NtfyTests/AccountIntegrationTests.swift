import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

import Ntfy

/// Account and token calls against a real ntfy server with auth enabled. Same settings as IntegrationTests:
/// NTFY_URL, NTFY_USER, NTFY_PASS, NTFY_TOKEN and NTFY_PROTECTED_TOPIC (see scripts/start_ntfy.sh).
final class AccountIntegrationTests: XCTestCase {
    private struct Settings {
        var url: URL
        var user: String
        var pass: String
        var token: String
        var topic: String
    }

    private func settings() throws -> Settings {
        let env = ProcessInfo.processInfo.environment
        guard let u = env["NTFY_URL"], let url = URL(string: u), let user = env["NTFY_USER"], let pass = env["NTFY_PASS"],
            let token = env["NTFY_TOKEN"], let topic = env["NTFY_PROTECTED_TOPIC"]
        else {
            if env["NTFY_REQUIRED"] == "1" { XCTFail("ntfy auth settings must be set in CI") }
            throw XCTSkip("ntfy auth settings not set")
        }
        return Settings(url: url, user: user, pass: pass, token: token, topic: topic)
    }

    private func client(_ s: Settings, _ auth: NtfyClient.Auth) throws -> NtfyClient {
        try NtfyClient(baseURL: s.url, auth: auth)
    }

    func testAccountInfo() async throws {
        let s = try settings()
        let me = try await client(s, .basic(username: s.user, password: s.pass)).account()
        XCTAssertEqual(me.username, s.user)
        XCTAssertEqual(me.role, .user)
        XCTAssertFalse(me.isAnonymous)
        let limits = try XCTUnwrap(me.limits)
        XCTAssertGreaterThan(limits.messages, 0)
        XCTAssertGreaterThan(limits.attachmentFileSize, 0)
        let stats = try XCTUnwrap(me.stats)
        XCTAssertLessThanOrEqual(stats.messagesRemaining, limits.messages)
        XCTAssertNotNil(stats.resetAt)
        XCTAssertTrue(me.tokens.contains { $0.token == s.token }, "the CI token is listed")

        // The same account through the token.
        let viaToken = try await client(s, .token(s.token)).account()
        XCTAssertEqual(viaToken.username, s.user)

        let anon = try await client(s, .none).account()
        XCTAssertTrue(anon.isAnonymous)
        XCTAssertEqual(anon.username, "*")
        XCTAssertEqual(anon.tokens, [])
        XCTAssertNotNil(anon.limits)

        do {
            _ = try await client(s, .basic(username: s.user, password: s.pass + "x")).account()
            XCTFail("wrong password should fail")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 401)
        }
    }

    func testAccessTokenLifecycle() async throws {
        let s = try settings()
        let admin = try client(s, .basic(username: s.user, password: s.pass))
        let label = "it-" + UUID().uuidString.prefix(8).lowercased()
        let inOneHour = Date().addingTimeInterval(3600)

        let made = try await admin.createAccessToken(label: label, expires: .at(inOneHour))
        addTeardownBlock { try? await admin.deleteAccessToken(made.token) }
        XCTAssertTrue(made.token.hasPrefix("tk_"))
        XCTAssertEqual(made.label, label)
        XCTAssertEqual(
            try XCTUnwrap(made.expires).timeIntervalSince1970, inOneHour.timeIntervalSince1970.rounded(.down), accuracy: 1)
        XCTAssertFalse(made.provisioned)

        // The new token works and is listed.
        let script = try client(s, .token(made.token))
        try await script.publish(topic: s.topic, "from a new token")
        let listed = try await admin.account().tokens.first { $0.token == made.token }
        XCTAssertEqual(listed?.label, label)

        // Rename keeps the expiry.
        let renamed = try await admin.updateAccessToken(made.token, label: label + "-r")
        XCTAssertEqual(renamed.label, label + "-r")
        XCTAssertEqual(renamed.expires, made.expires)

        // No arguments from the token itself: the server extends it by 72 hours.
        let extended = try await script.updateAccessToken()
        XCTAssertEqual(extended.token, made.token)
        XCTAssertEqual(try XCTUnwrap(extended.expires).timeIntervalSinceNow, 72 * 3600, accuracy: 120)
        XCTAssertEqual(extended.label, label + "-r")

        let forever = try await admin.updateAccessToken(made.token, expires: .never)
        XCTAssertNil(forever.expires)

        try await admin.deleteAccessToken(made.token)
        do {
            try await script.publish(topic: s.topic, "after delete")
            XCTFail("deleted token should fail")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 401)
        }
        let gone = try await admin.account().tokens.contains { $0.token == made.token }
        XCTAssertFalse(gone)
    }

    func testDeleteOwnTokenLogsOut() async throws {
        let s = try settings()
        let admin = try client(s, .basic(username: s.user, password: s.pass))
        let t = try await admin.createAccessToken(label: "it-self", expires: .after(600))
        addTeardownBlock { try? await admin.deleteAccessToken(t.token) }
        let c = try client(s, .token(t.token))
        _ = try await c.account()
        try await c.deleteAccessToken()
        do {
            _ = try await c.account()
            XCTFail("token should be gone")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 401)
        }
        // The CI token is untouched.
        _ = try await client(s, .token(s.token)).account()
    }

    func testTokenCallsNeedALogin() async throws {
        let s = try settings()
        do {
            _ = try await client(s, .none).createAccessToken(label: "anon")
            XCTFail("anonymous token create should fail")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 401)
        }
    }

    func testServerConfig() async throws {
        let s = try settings()
        let cfg = try await client(s, .none).serverConfig()
        XCTAssertFalse(cfg.requireLogin)
        XCTAssertTrue(cfg.enableReservations, "start_ntfy.sh turns reservations on")
        XCTAssertFalse(cfg.disallowedTopics.isEmpty)
    }
}
