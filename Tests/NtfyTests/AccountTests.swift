import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import Ntfy

final class AccountTests: XCTestCase {
    private func client(_ auth: NtfyClient.Auth = .basic(username: "phil", password: "pw")) throws -> NtfyClient {
        try NtfyClient(baseURL: URL(string: "https://ntfy.example.com/sub/")!, auth: auth, session: StubProtocol.session())
    }

    private let accountJSON = json(
        #"""
        {"username":"phil","role":"user","sync_topic":"st","provisioned":true,
         "language":"en","notification":{"sound":"ding"},"subscriptions":[{"base_url":"https://x","topic":"y"}],
         "reservations":[{"topic":"backups","everyone":"deny-all"}],
         "tokens":[{"token":"tk_aaaaaaaaaaaaaaaaaaaaaaaaaaaaa","label":"script","last_access":1700000000,
                    "last_origin":"198.51.100.7","expires":1800000000},
                   {"token":"tk_bbbbbbbbbbbbbbbbbbbbbbbbbbbbb","last_access":1700000001,"provisioned":true}],
         "tier":{"code":"pro","name":"Pro"},
         "limits":{"basis":"tier","messages":20000,"messages_expiry_duration":86400,"emails":50,"calls":10,
                   "reservations":5,"attachment_total_size":104857600,"attachment_file_size":15728640,
                   "attachment_expiry_duration":10800,"attachment_bandwidth":524288000},
         "stats":{"messages":12,"messages_remaining":19988,"emails":1,"emails_remaining":49,"calls":0,
                  "calls_remaining":10,"reservations":1,"reservations_remaining":4,"attachment_total_size":2048,
                  "attachment_total_size_remaining":104855552,"reset_at":1700006400},
         "billing":{"customer":true}}
        """#)

    func testAccount() async throws {
        let body = accountJSON
        StubProtocol.reset { _ in (200, body) }
        let a = try await client().account()

        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.method, "GET")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account")
        XCTAssertEqual(r.header("Authorization"), "Basic " + Data("phil:pw".utf8).base64EncodedString())

        XCTAssertEqual(a.username, "phil")
        XCTAssertEqual(a.role, .user)
        XCTAssertFalse(a.isAnonymous)
        XCTAssertTrue(a.provisioned)
        XCTAssertEqual(a.tier, Account.Tier(code: "pro", name: "Pro"))
        XCTAssertEqual(a.reservations, [Account.Reservation(topic: "backups", everyone: "deny-all")])

        let limits = try XCTUnwrap(a.limits)
        XCTAssertEqual(limits.basis, "tier")
        XCTAssertEqual(limits.messages, 20000)
        XCTAssertEqual(limits.messageExpiry, 86400)
        XCTAssertEqual(limits.emails, 50)
        XCTAssertEqual(limits.calls, 10)
        XCTAssertEqual(limits.reservations, 5)
        XCTAssertEqual(limits.attachmentTotalSize, 104_857_600)
        XCTAssertEqual(limits.attachmentFileSize, 15_728_640)
        XCTAssertEqual(limits.attachmentExpiry, 10800)
        XCTAssertEqual(limits.attachmentBandwidth, 524_288_000)

        let stats = try XCTUnwrap(a.stats)
        XCTAssertEqual(stats.messages, 12)
        XCTAssertEqual(stats.messagesRemaining, 19988)
        XCTAssertEqual(stats.emails, 1)
        XCTAssertEqual(stats.emailsRemaining, 49)
        XCTAssertEqual(stats.callsRemaining, 10)
        XCTAssertEqual(stats.reservations, 1)
        XCTAssertEqual(stats.reservationsRemaining, 4)
        XCTAssertEqual(stats.attachmentTotalSize, 2048)
        XCTAssertEqual(stats.attachmentTotalSizeRemaining, 104_855_552)
        XCTAssertEqual(stats.resetAt, Date(timeIntervalSince1970: 1_700_006_400))

        XCTAssertEqual(a.tokens.count, 2)
        XCTAssertEqual(
            a.tokens[0],
            AccessToken(
                token: "tk_aaaaaaaaaaaaaaaaaaaaaaaaaaaaa", label: "script", lastAccess: Date(timeIntervalSince1970: 1_700_000_000),
                lastOrigin: "198.51.100.7", expires: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertNil(a.tokens[1].label)
        XCTAssertNil(a.tokens[1].expires, "no expires field means the token doesn't expire")
        XCTAssertNil(a.tokens[1].lastOrigin)
        XCTAssertTrue(a.tokens[1].provisioned)
    }

    func testAnonymousAccountAndUnknownRole() async throws {
        StubProtocol.reset { _ in
            (200, json(#"{"username":"*","role":"anonymous","limits":{"basis":"ip","messages":250},"stats":{"messages":3}}"#))
        }
        let a = try await client(.none).account()
        XCTAssertEqual(StubProtocol.requests.first?.header("Authorization"), nil)
        XCTAssertEqual(a.username, "*")
        XCTAssertTrue(a.isAnonymous)
        XCTAssertEqual(a.limits?.messages, 250)
        XCTAssertEqual(a.limits?.emails, 0, "missing numbers read as 0")
        XCTAssertNil(a.stats?.resetAt)
        XCTAssertNil(a.tier)
        XCTAssertEqual(a.tokens, [])
        XCTAssertEqual(a.reservations, [])

        StubProtocol.reset { _ in (200, json(#"{"username":"x","role":"auditor"}"#)) }
        let b = try await client().account()
        XCTAssertEqual(b.role, .other("auditor"))
        XCTAssertNil(b.limits)
    }

    func testAccountErrors() async throws {
        StubProtocol.reset { _ in
            (401, json(#"{"code":40101,"http":401,"error":"unauthorized","link":"https://ntfy.sh/docs/publish/#authentication"}"#))
        }
        do {
            _ = try await client().account()
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 401)
            if case .server(_, let code, _, _) = e { XCTAssertEqual(code, 40101) } else { XCTFail("\(e)") }
        }

        StubProtocol.reset { _ in (200, json("<html>proxy login</html>")) }
        do {
            _ = try await client().account()
            XCTFail("expected an error")
        } catch let e as NtfyError {
            guard case .invalidResponse = e else { return XCTFail("\(e)") }
        }
    }

    func testCreateAccessToken() async throws {
        StubProtocol.reset { _ in
            (200, json(#"{"token":"tk_ccccccccccccccccccccccccccccc","label":"ci","last_access":1700000000,"last_origin":"203.0.113.9","expires":1700003600}"#))
        }
        let c = try client()
        let t = try await c.createAccessToken(label: "ci", expires: .at(Date(timeIntervalSince1970: 1_700_003_600.9)))
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account/token")
        XCTAssertEqual(r.header("Content-Type"), "application/json")
        let o = object(r.body)
        XCTAssertEqual(o["label"] as? String, "ci")
        XCTAssertEqual(o["expires"] as? Int, 1_700_003_600)
        XCTAssertEqual(t.token, "tk_ccccccccccccccccccccccccccccc")
        XCTAssertEqual(t.label, "ci")
        XCTAssertEqual(t.lastOrigin, "203.0.113.9")
        XCTAssertEqual(t.expires, Date(timeIntervalSince1970: 1_700_003_600))

        _ = try await c.createAccessToken(expires: .never)
        XCTAssertEqual(object(StubProtocol.requests[1].body) as NSDictionary, ["expires": 0] as NSDictionary)

        _ = try await c.createAccessToken()
        XCTAssertEqual(object(StubProtocol.requests[2].body) as NSDictionary, [:] as NSDictionary, "server default expiry")
    }

    func testUpdateAccessToken() async throws {
        StubProtocol.reset { _ in (200, json(#"{"token":"tk_ddddddddddddddddddddddddddddd","label":"renamed"}"#)) }
        let c = try client()
        let t = try await c.updateAccessToken("tk_ddddddddddddddddddddddddddddd", label: "renamed")
        var r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "PATCH")
        XCTAssertEqual(r.url.path, "/sub/v1/account/token")
        XCTAssertEqual(
            object(r.body) as NSDictionary,
            ["token": "tk_ddddddddddddddddddddddddddddd", "label": "renamed"] as NSDictionary)
        XCTAssertEqual(t.label, "renamed")
        XCTAssertNil(t.expires)

        // No arguments: the server extends the client's own token.
        try await c.updateAccessToken()
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(object(r.body) as NSDictionary, [:] as NSDictionary)

        try await c.updateAccessToken(expires: .never)
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(object(r.body) as NSDictionary, ["expires": 0] as NSDictionary)
    }

    func testDeleteAccessToken() async throws {
        StubProtocol.reset { _ in (200, json(#"{"success":true}"#)) }
        let c = try client(.token("tk_own"))
        try await c.deleteAccessToken("tk_eeeeeeeeeeeeeeeeeeeeeeeeeeeee")
        var r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "DELETE")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account/token")
        XCTAssertEqual(r.header("X-Token"), "tk_eeeeeeeeeeeeeeeeeeeeeeeeeeeee")
        XCTAssertEqual(r.header("Authorization"), "Bearer tk_own")

        try await c.deleteAccessToken()
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertNil(r.header("X-Token"))

        StubProtocol.reset { _ in (409, json(#"{"code":40903,"http":409,"error":"conflict: cannot change or delete provisioned token"}"#)) }
        do {
            try await c.deleteAccessToken("tk_fixed")
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 409)
        }
    }

    func testBadTokenValuesNeverLeaveTheProcess() async throws {
        StubProtocol.reset { _ in (200, json(#"{"success":true}"#)) }
        let c = try client()
        for bad in ["", "tk_a\r\nX-Evil: 1", "tk a", "tk_ü"] {
            do {
                try await c.deleteAccessToken(bad)
                XCTFail("accepted \(bad.debugDescription)")
            } catch let e as NtfyError {
                XCTAssertEqual(e, .invalidHeader("X-Token"))
            }
            do {
                try await c.updateAccessToken(bad, label: "x")
                XCTFail("accepted \(bad.debugDescription)")
            } catch let e as NtfyError {
                XCTAssertEqual(e, .invalidHeader("X-Token"))
            }
        }
        XCTAssertEqual(StubProtocol.requests.count, 0)
    }

    func testAccessTokenIsRedacted() {
        let t = AccessToken(token: "tk_secretsecretsecretsecretsec", label: "ci")
        for text in ["\(t)", String(reflecting: t), { var s = ""; dump(t, to: &s); return s }()] {
            XCTAssertFalse(text.contains("tk_secret"), text)
        }
        XCTAssertTrue("\(t)".contains("ci"))
    }

    func testAccountOutputHidesTokens() async throws {
        let body = accountJSON
        StubProtocol.reset { _ in (200, body) }
        let a = try await client().account()
        var dumped = ""
        dump(a, to: &dumped)
        for text in ["\(a)", String(reflecting: a), dumped] {
            XCTAssertFalse(text.contains("tk_"), text)
        }
    }

    func testLastOriginPlaceholdersReadAsNil() throws {
        for origin in ["", "0.0.0.0", "invalid IP"] {
            let t = try JSONDecoder().decode(
                AccessToken.self, from: json(#"{"token":"tk_x","last_origin":"\#(origin)","label":""}"#))
            XCTAssertNil(t.lastOrigin, origin)
            XCTAssertNil(t.label)
        }
    }

    func testUpdateWithOnlyTheToken() async throws {
        StubProtocol.reset { _ in (200, json(#"{"token":"tk_g","expires":1700259200}"#)) }
        let t = try await client().updateAccessToken("tk_g")
        XCTAssertEqual(object(try XCTUnwrap(StubProtocol.requests.last).body) as NSDictionary, ["token": "tk_g"] as NSDictionary)
        XCTAssertEqual(t.expires, Date(timeIntervalSince1970: 1_700_259_200))
    }

    func testRedirectDelegateDropsXToken() {
        let d = CredentialStrippingRedirectDelegate()
        var prev = URLRequest(url: URL(string: "https://ntfy.example.com/v1/account/token")!)
        prev.setValue("tk_gone", forHTTPHeaderField: "X-Token")
        var next = URLRequest(url: URL(string: "https://other.example.net/v1/account/token")!)
        next.setValue("tk_gone", forHTTPHeaderField: "X-Token")
        XCTAssertNil(d.redirected(next, original: prev.url, previous: prev).value(forHTTPHeaderField: "X-Token"))
        let same = URLRequest(url: URL(string: "https://ntfy.example.com/v1/account/token2")!)
        XCTAssertEqual(d.redirected(same, original: prev.url, previous: prev).value(forHTTPHeaderField: "X-Token"), "tk_gone")
    }

    func testExpiryAfter() {
        let before = Date()
        guard case .at(let d) = AccessToken.Expiry.after(3600) else { return XCTFail() }
        XCTAssertEqual(d.timeIntervalSince(before), 3600, accuracy: 5)
        XCTAssertEqual(AccessToken.Expiry.never.unixSeconds, 0)
        XCTAssertEqual(AccessToken.Expiry.at(Date(timeIntervalSince1970: 0.5)).unixSeconds, 1, "never sent as 0 by accident")
        XCTAssertEqual(AccessToken.Expiry.at(Date(timeIntervalSince1970: -50)).unixSeconds, 1)
        XCTAssertEqual(AccessToken.Expiry.at(.distantFuture).unixSeconds, 64_092_211_200)
        XCTAssertEqual(AccessToken.Expiry.at(Date(timeIntervalSince1970: 1e300)).unixSeconds, 253_402_300_799)
        XCTAssertEqual(AccessToken.Expiry.after(.infinity).unixSeconds, 253_402_300_799)
        XCTAssertEqual(AccessToken.Expiry.after(-.infinity).unixSeconds, 1)
        XCTAssertEqual(AccessToken.Expiry.at(Date(timeIntervalSince1970: .nan)).unixSeconds, 1)

        let a = Account(username: "u", role: .user, limits: Account.Limits(messages: 5), stats: Account.Stats(messages: 1))
        XCTAssertEqual(a.limits?.messages, 5)
        XCTAssertEqual(ServerConfig(enableLogin: true).enableLogin, true)
    }

    func testServerConfig() async throws {
        StubProtocol.reset { _ in
            (
                200,
                json(
                    #"{"base_url":"https://ntfy.example.com","app_root":"/app","enable_login":true,"require_login":false,"enable_signup":false,"enable_payments":false,"enable_calls":false,"enable_emails":true,"enable_reset_password":false,"enable_reservations":true,"enable_web_push":false,"billing_contact":"","disallowed_topics":["docs","v1"],"config_hash":"abc"}"#
                )
            )
        }
        let cfg = try await client(.none).serverConfig()
        XCTAssertEqual(StubProtocol.requests.first?.url.path, "/sub/v1/config")
        XCTAssertEqual(cfg.baseURL, "https://ntfy.example.com")
        XCTAssertTrue(cfg.enableLogin)
        XCTAssertFalse(cfg.requireLogin)
        XCTAssertTrue(cfg.enableEmails)
        XCTAssertTrue(cfg.enableReservations)
        XCTAssertFalse(cfg.enableWebPush)
        XCTAssertEqual(cfg.disallowedTopics, ["docs", "v1"])

        StubProtocol.reset { _ in (200, json("{}")) }
        let old = try await client(.none).serverConfig()
        XCTAssertEqual(old.baseURL, "")
        XCTAssertFalse(old.enableLogin)
        XCTAssertEqual(old.disallowedTopics, [])
    }
}
