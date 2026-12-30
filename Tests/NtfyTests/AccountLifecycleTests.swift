import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import Ntfy

final class AccountLifecycleTests: XCTestCase {
    private func client(_ auth: NtfyClient.Auth = .basic(username: "phil", password: "pw")) throws -> NtfyClient {
        try NtfyClient(baseURL: URL(string: "https://ntfy.example.com/sub/")!, auth: auth, session: StubProtocol.session())
    }

    private func body(_ r: StubProtocol.Recorded) -> NSDictionary {
        ((try? JSONSerialization.jsonObject(with: r.body, options: [.fragmentsAllowed])) as? NSDictionary) ?? [:]
    }

    private let ok = json(#"{"success":true}"#)

    func testSignUpSendsOnlyWhatIsSet() async throws {
        let ok = self.ok
        StubProtocol.reset { _ in (200, ok) }
        let c = try client(.none)
        try await c.signUp(username: "kim", password: "secret")
        var r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account")
        XCTAssertEqual(r.header("Content-Type"), "application/json")
        XCTAssertNil(r.header("Authorization"))
        XCTAssertEqual(body(r), ["username": "kim", "password": "secret"] as NSDictionary)

        try await c.signUp(username: "kim", password: "secret", email: "kim@example.com", acceptTerms: true)
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(
            body(r),
            ["username": "kim", "password": "secret", "email": "kim@example.com", "accept_terms": true] as NSDictionary)

        try await c.signUp(username: "kim", password: "secret", email: "", acceptTerms: false)
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(body(r), ["username": "kim", "password": "secret"] as NSDictionary)
    }

    func testSignUpErrorsCarryTheServerCode() async throws {
        StubProtocol.reset { _ in
            (400, json(#"{"code":40073,"http":400,"error":"invalid request: terms of service must be accepted to sign up"}"#))
        }
        do {
            try await client(.none).signUp(username: "kim", password: "secret")
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 400)
            if case .server(_, let code, _, _) = e { XCTAssertEqual(code, 40073) } else { XCTFail("\(e)") }
        }
    }

    func testPasswordCallsDoNotFollowRedirects() async throws {
        StubProtocol.reset { _ in (307, Data()) }
        StubProtocol.responseHeaders.withLock { $0 = ["Location": "https://elsewhere.example.com/v1/account"] }
        let c = try client()
        let calls: [(String, () async throws -> Void)] = [
            ("signUp", { try await c.signUp(username: "kim", password: "secret") }),
            ("deleteAccount", { try await c.deleteAccount(password: "pw") }),
        ]
        for (name, call) in calls {
            do {
                try await call()
                XCTFail("\(name) should not follow the redirect")
            } catch NtfyError.invalidResponse(let message) {
                XCTAssertTrue(message.contains("elsewhere.example.com"), "\(name): \(message)")
            }
        }
        XCTAssertEqual(StubProtocol.requests.count, 2, "nothing was sent to the new location")
    }

    func testDeleteAccount() async throws {
        let ok = self.ok
        StubProtocol.reset { _ in (200, ok) }
        try await client(.token("tk_abc")).deleteAccount(password: "pw")
        let r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "DELETE")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account")
        XCTAssertEqual(r.header("Content-Type"), "application/json")
        XCTAssertEqual(body(r), ["password": "pw"] as NSDictionary)
    }

    func testAddAndRenameSyncedSubscription() async throws {
        StubProtocol.reset { r in (200, r.body) }
        let c = try client()
        let added = try await c.addSyncedSubscription(topic: "backups", displayName: "Backups")
        var r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account/subscription")
        XCTAssertEqual(
            body(r),
            ["base_url": "https://ntfy.example.com/sub", "topic": "backups", "display_name": "Backups"] as NSDictionary)
        XCTAssertEqual(added, SyncedSubscription(baseURL: "https://ntfy.example.com/sub", topic: "backups", displayName: "Backups"))

        let other = try await c.addSyncedSubscription(topic: "alerts", baseURL: URL(string: "https://ntfy.sh")!)
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(body(r)["base_url"] as? String, "https://ntfy.sh")
        XCTAssertTrue(body(r)["display_name"] is NSNull, "no name goes as null")
        XCTAssertNil(other.displayName)

        let renamed = try await c.renameSyncedSubscription(topic: "backups", displayName: "Nightly")
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "PATCH")
        XCTAssertEqual(r.url.path, "/sub/v1/account/subscription")
        XCTAssertEqual(renamed.displayName, "Nightly")

        _ = try await c.renameSyncedSubscription(topic: "backups", displayName: nil)
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertTrue(body(r)["display_name"] is NSNull, "a clear sends null")
    }

    func testRemoveSyncedSubscriptionUsesHeaders() async throws {
        let ok = self.ok
        StubProtocol.reset { _ in (200, ok) }
        let c = try client()
        try await c.removeSyncedSubscription(topic: "backups")
        let r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "DELETE")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account/subscription")
        XCTAssertEqual(r.header("X-BaseURL"), "https://ntfy.example.com/sub")
        XCTAssertEqual(r.header("X-Topic"), "backups")
        XCTAssertTrue(r.body.isEmpty)
    }

    func testSyncedSubscriptionCallsCheckTheirInput() async throws {
        StubProtocol.reset { _ in (200, json("{}")) }
        let c = try client()
        for bad in ["", "has space", "a/b", String(repeating: "x", count: 65)] {
            do {
                try await c.addSyncedSubscription(topic: bad)
                XCTFail("\(bad) should be rejected")
            } catch NtfyError.invalidTopic {
            }
        }
        // Rename and remove take any entry another app may have stored, as long as it fits the request.
        for bad in ["", "line\nbreak", "ünicode"] {
            do {
                try await c.removeSyncedSubscription(topic: bad)
                XCTFail("\(bad) should be rejected")
            } catch NtfyError.invalidTopic {
            }
        }
        do {
            try await c.renameSyncedSubscription(topic: "", displayName: "x")
            XCTFail("an empty topic should be rejected")
        } catch NtfyError.invalidTopic {
        }
        let badURLs = [
            "ftp://ntfy.example.com", "https://user:pw@ntfy.example.com", "https://user@ntfy.example.com",
            "https://ntfy.example.com/?auth=abc", "https://ntfy.example.com/#x", "file:///tmp/x",
        ]
        for raw in badURLs {
            let url = try XCTUnwrap(URL(string: raw))
            do {
                try await c.addSyncedSubscription(topic: "ok", baseURL: url)
                XCTFail("\(raw) should be rejected")
            } catch NtfyError.invalidBaseURL(let why) {
                XCTAssertFalse(why.contains("pw") || why.contains("abc"), "the error doesn't repeat the URL: \(why)")
            }
            do {
                try await c.removeSyncedSubscription(topic: "ok", baseURL: url)
                XCTFail("\(raw) should be rejected")
            } catch NtfyError.invalidBaseURL {
            }
            do {
                try await c.renameSyncedSubscription(topic: "ok", baseURL: url, displayName: nil)
                XCTFail("\(raw) should be rejected")
            } catch NtfyError.invalidBaseURL {
            }
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty, "bad input never leaves the process")
    }

    func testExplicitBaseURLIsSentAsGiven() async throws {
        let ok = self.ok
        StubProtocol.reset { _ in (200, ok) }
        let c = try client()
        try await c.removeSyncedSubscription(topic: "Odd.Name", baseURL: URL(string: "https://other.example.com/ntfy/")!)
        let r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.header("X-BaseURL"), "https://other.example.com/ntfy/", "an entry stored with a slash can be removed")
        XCTAssertEqual(r.header("X-Topic"), "Odd.Name")
    }

    func testAdminSignUpSendsTheLogin() async throws {
        let ok = self.ok
        StubProtocol.reset { _ in (200, ok) }
        try await client(.basic(username: "admin", password: "pw")).signUp(username: "kim", password: "secret")
        let r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.header("Authorization"), "Basic " + Data("admin:pw".utf8).base64EncodedString())
    }

    func testAccountReadsSubscriptionsEmailsAndPhones() throws {
        let data = json(
            #"""
            {"username":"phil","role":"user","sync_topic":"st_abc",
             "subscriptions":[{"base_url":"https://ntfy.sh","topic":"backups","display_name":"Backups"},
                              {"base_url":"https://ntfy.sh","topic":"alerts","display_name":null}],
             "emails":[{"address":"phil@example.com","primary":true},{"address":"new@example.com","pending":true}],
             "phone_numbers":["+15555550100"]}
            """#)
        let a = try JSONDecoder().decode(Account.self, from: data)
        XCTAssertEqual(a.syncTopic, "st_abc")
        XCTAssertEqual(
            a.syncedSubscriptions,
            [
                SyncedSubscription(baseURL: "https://ntfy.sh", topic: "backups", displayName: "Backups"),
                SyncedSubscription(baseURL: "https://ntfy.sh", topic: "alerts"),
            ])
        XCTAssertEqual(
            a.emails,
            [Account.Email(address: "phil@example.com", primary: true), Account.Email(address: "new@example.com", pending: true)])
        XCTAssertEqual(a.phoneNumbers, ["+15555550100"])

        let anon = try JSONDecoder().decode(Account.self, from: json(#"{"username":"*","role":"anonymous"}"#))
        XCTAssertNil(anon.syncTopic)
        XCTAssertEqual(anon.syncedSubscriptions, [])
        XCTAssertEqual(anon.emails, [])
        XCTAssertEqual(anon.phoneNumbers, [])
    }

    func testServerConfigReadsLinks() throws {
        let data = json(
            #"{"enable_signup":true,"enable_reset_password":true,"terms_url":"https://example.com/terms","privacy_url":"","legal_notice_url":"https://example.com/legal","billing_contact":"billing@example.com"}"#
        )
        let cfg = try JSONDecoder().decode(ServerConfig.self, from: data)
        XCTAssertTrue(cfg.enableSignup)
        XCTAssertTrue(cfg.enableResetPassword)
        XCTAssertEqual(cfg.termsURL, URL(string: "https://example.com/terms"))
        XCTAssertNil(cfg.privacyURL, "empty means not set")
        XCTAssertEqual(cfg.legalNoticeURL, URL(string: "https://example.com/legal"))
        XCTAssertEqual(cfg.billingContact, "billing@example.com")
        XCTAssertNil(try JSONDecoder().decode(ServerConfig.self, from: json(#"{"billing_contact":""}"#)).billingContact)

        let old = try JSONDecoder().decode(ServerConfig.self, from: json("{}"))
        XCTAssertFalse(old.enableResetPassword)
        XCTAssertNil(old.termsURL)
        XCTAssertNil(old.billingContact)
    }
}
