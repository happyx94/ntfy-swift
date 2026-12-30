import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

import Ntfy

/// Sign-up, account deletion and synced subscriptions against a real ntfy server (see scripts/start_ntfy.sh, which
/// turns sign-up on and sets a terms URL). Uses NTFY_URL, NTFY_ADMIN_USER/PASS and NTFY_USER/PASS. Every account
/// made here gets a fresh name and is deleted again.
final class AccountLifecycleIntegrationTests: XCTestCase {
    private struct Settings {
        var url: URL
        var admin: NtfyClient.Auth
        var user: NtfyClient.Auth
    }

    private func settings() throws -> Settings {
        let env = ProcessInfo.processInfo.environment
        guard let u = env["NTFY_URL"], let url = URL(string: u),
            let au = env["NTFY_ADMIN_USER"], let ap = env["NTFY_ADMIN_PASS"],
            let tu = env["NTFY_USER"], let tp = env["NTFY_PASS"]
        else {
            if env["NTFY_REQUIRED"] == "1" { XCTFail("ntfy admin settings must be set in CI") }
            throw XCTSkip("ntfy admin settings not set")
        }
        return Settings(url: url, admin: .basic(username: au, password: ap), user: .basic(username: tu, password: tp))
    }

    private func client(_ s: Settings, _ auth: NtfyClient.Auth) throws -> NtfyClient {
        try NtfyClient(baseURL: s.url, auth: auth)
    }

    private func newName() -> String { "it-acct-" + UUID().uuidString.prefix(8).lowercased() }

    private func expectStatus(
        _ status: Int, code: Int? = nil, _ what: String, _ call: () async throws -> Void
    ) async {
        do {
            try await call()
            XCTFail("\(what): expected HTTP \(status)")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, status, "\(what): \(e)")
            if let code, case .server(_, let got, _, _) = e { XCTAssertEqual(got, code, "\(what): \(e)") }
        } catch {
            XCTFail("\(what): \(error)")
        }
    }

    func testConfigShowsSignUpAndTerms() async throws {
        let s = try settings()
        let cfg = try await client(s, .none).serverConfig()
        XCTAssertTrue(cfg.enableSignup, "start_ntfy.sh turns sign-up on")
        XCTAssertEqual(cfg.termsURL, URL(string: "https://example.com/terms"))
        // start_ntfy.sh sets 2026-01-01 and 2099-01-01 (UTC).
        XCTAssertEqual(cfg.termsLastUpdated, Date(timeIntervalSince1970: 1_767_225_600))
        XCTAssertEqual(cfg.termsAcceptDeadline, Date(timeIntervalSince1970: 4_070_908_800))
    }

    func testAcceptTermsAfterTheyChanged() async throws {
        let s = try settings()
        let cfg = try await client(s, .none).serverConfig()
        let name = newName()
        let password = "pw-" + UUID().uuidString
        let login = try client(s, .basic(username: name, password: password))
        addTeardownBlock { try? await login.deleteAccount(password: password) }

        // Created by an admin, so the user never accepted anything.
        try await client(s, s.admin).signUp(username: name, password: password)
        var me = try await login.account()
        XCTAssertNil(me.termsAccepted)
        XCTAssertTrue(me.mustAcceptTerms(cfg))

        try await login.acceptTerms()
        me = try await login.account()
        let accepted = try XCTUnwrap(me.termsAccepted)
        XCTAssertLessThan(abs(accepted.timeIntervalSinceNow), 300)
        XCTAssertFalse(me.mustAcceptTerms(cfg))
        // Accepting again is fine.
        try await login.acceptTerms()

        let admin = try await client(s, s.admin).account()
        XCTAssertFalse(admin.mustAcceptTerms(cfg), "admins are exempt")
        await expectStatus(401, "accept without a login") { try await self.client(s, .none).acceptTerms() }
    }

    /// Against the second server from start_ntfy.sh, whose terms deadline has passed (NTFY_LATE_URL/USER/PASS).
    func testLockedOutUntilTermsAccepted() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let u = env["NTFY_LATE_URL"], let url = URL(string: u), let user = env["NTFY_LATE_USER"],
            let pass = env["NTFY_LATE_PASS"]
        else {
            if env["NTFY_REQUIRED"] == "1" { XCTFail("NTFY_LATE_* must be set in CI") }
            throw XCTSkip("NTFY_LATE_* not set")
        }
        let late = try NtfyClient(baseURL: url, auth: .basic(username: user, password: pass))
        let topic = "it-late-" + UUID().uuidString.prefix(8).lowercased()

        let cfg = try await late.serverConfig()
        XCTAssertNotNil(cfg.termsAcceptDeadline)
        var me = try await late.account()
        XCTAssertTrue(me.mustAcceptTerms(cfg))

        func expectLocked(_ what: String, _ call: () async throws -> Void) async {
            do {
                try await call()
                XCTFail("\(what): expected 40303")
            } catch let e as NtfyError {
                XCTAssertTrue(e.isTermsNotAccepted, "\(what): \(e)")
                if case .server(_, _, _, let link) = e { XCTAssertEqual(link, "https://example.com/terms", what) }
            } catch {
                XCTFail("\(what): \(error)")
            }
        }
        await expectLocked("publish") { _ = try await late.publish(topic: topic, "before") }
        // The subscription stops on the 403 instead of reconnecting.
        await expectLocked("subscribe") {
            for try await _ in late.subscribe(topics: [topic]) {}
        }

        try await late.acceptTerms()
        let sent = try await late.publish(topic: topic, "after")
        XCTAssertEqual(sent.message, "after")
        me = try await late.account()
        XCTAssertFalse(me.mustAcceptTerms(cfg))
    }

    func testSignUpNeedsTheTermsThenDeleteAccount() async throws {
        let s = try settings()
        let anon = try client(s, .none)
        let name = newName()
        let password = "pw-" + UUID().uuidString
        let login = try client(s, .basic(username: name, password: password))
        addTeardownBlock { try? await login.deleteAccount(password: password) }

        await expectStatus(400, code: 40073, "sign-up without accepting the terms") {
            try await anon.signUp(username: name, password: password)
        }
        try await anon.signUp(username: name, password: password, acceptTerms: true)
        await expectStatus(409, code: 40901, "the same name again") {
            try await anon.signUp(username: name, password: password, acceptTerms: true)
        }
        await expectStatus(400, code: 40050, "sign-up with a malformed e-mail address") {
            try await anon.signUp(username: self.newName(), password: password, email: "not-an-address", acceptTerms: true)
        }
        await expectStatus(401, "sign-up from a logged-in user who isn't an admin") {
            try await self.client(s, s.user).signUp(username: self.newName(), password: password, acceptTerms: true)
        }

        let me = try await login.account()
        XCTAssertEqual(me.username, name)
        XCTAssertEqual(me.role, .user)
        XCTAssertNotNil(me.syncTopic)
        // Accepting at sign-up counts for the current terms.
        XCTAssertNotNil(me.termsAccepted)
        let cfg = try await anon.serverConfig()
        XCTAssertFalse(me.mustAcceptTerms(cfg))

        let token = try await login.createAccessToken(label: "it-delete", expires: .after(600))
        let viaToken = try client(s, .token(token.token))
        await expectStatus(400, code: 40000, "delete with an empty password") {
            try await viaToken.deleteAccount(password: "")
        }
        await expectStatus(400, code: 40026, "delete with the wrong password") {
            try await viaToken.deleteAccount(password: "not-it")
        }
        // A token login still needs the password.
        try await viaToken.deleteAccount(password: password)
        await expectStatus(401, "password after the delete") { _ = try await login.account() }
        await expectStatus(401, "token after the delete") { _ = try await viaToken.account() }
    }

    func testAdminCreatesUserWithoutTerms() async throws {
        let s = try settings()
        let name = newName()
        let password = "pw-" + UUID().uuidString
        let login = try client(s, .basic(username: name, password: password))
        addTeardownBlock { try? await login.deleteAccount(password: password) }

        try await client(s, s.admin).signUp(username: name, password: password)
        let me = try await login.account()
        XCTAssertEqual(me.username, name)
        XCTAssertEqual(me.role, .user)
        try await login.deleteAccount(password: password)
        await expectStatus(401, "after the delete") { _ = try await login.account() }
    }

    func testSyncedSubscriptionLifecycle() async throws {
        let s = try settings()
        let name = newName()
        let password = "pw-" + UUID().uuidString
        try await client(s, s.admin).signUp(username: name, password: password)
        let login = try client(s, .basic(username: name, password: password))
        addTeardownBlock { try? await login.deleteAccount(password: password) }

        let topic = "it-sync-" + UUID().uuidString.prefix(8).lowercased()
        // Nothing stored yet: the server answers with an empty body.
        try await login.removeSyncedSubscription(topic: topic)
        let added = try await login.addSyncedSubscription(topic: topic, displayName: "First")
        XCTAssertEqual(added.topic, topic)
        XCTAssertEqual(added.displayName, "First")
        let other = try await login.addSyncedSubscription(topic: topic, baseURL: URL(string: "https://ntfy.sh")!)
        XCTAssertEqual(other.baseURL, "https://ntfy.sh")

        await expectStatus(409, code: 40903, "the same topic on the same server again") {
            try await login.addSyncedSubscription(topic: topic)
        }

        var listed = try await login.account().syncedSubscriptions
        XCTAssertEqual(listed.count, 2, "\(listed)")
        XCTAssertEqual(listed.first { $0.baseURL != "https://ntfy.sh" }?.displayName, "First")

        let renamed = try await login.renameSyncedSubscription(topic: topic, displayName: "Second")
        XCTAssertEqual(renamed.displayName, "Second")
        _ = try await login.renameSyncedSubscription(topic: topic, baseURL: URL(string: "https://ntfy.sh")!, displayName: "Elsewhere")
        _ = try await login.renameSyncedSubscription(topic: topic, displayName: nil)
        listed = try await login.account().syncedSubscriptions
        let mine = try XCTUnwrap(listed.first { $0.baseURL != "https://ntfy.sh" })
        XCTAssertNil(mine.displayName, "a rename to nil clears it")
        XCTAssertEqual(listed.first { $0.baseURL == "https://ntfy.sh" }?.displayName, "Elsewhere")

        await expectStatus(404, "rename of a topic the account doesn't have") {
            try await login.renameSyncedSubscription(topic: topic + "-x", displayName: "x")
        }

        try await login.removeSyncedSubscription(topic: topic)
        listed = try await login.account().syncedSubscriptions
        XCTAssertEqual(listed.map(\.baseURL), ["https://ntfy.sh"])
        try await login.removeSyncedSubscription(topic: topic)  // already gone: still fine
        try await login.removeSyncedSubscription(topic: topic, baseURL: URL(string: "https://ntfy.sh")!)
        let empty = try await login.account().syncedSubscriptions
        XCTAssertEqual(empty, [])

        await expectStatus(401, "synced subscriptions need a login") {
            try await self.client(s, .none).addSyncedSubscription(topic: topic)
        }
    }
}
