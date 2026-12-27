import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

import Ntfy

/// Reservations, password changes and settings against a real ntfy server (see scripts/start_ntfy.sh). Uses
/// NTFY_URL plus NTFY_MEMBER_USER/PASS (a user on a tier with 2 reservations), NTFY_PW_USER/PASS (a user whose
/// password the tests change and restore) and NTFY_USER/PASS (a user without a tier).
final class AccountChangesIntegrationTests: XCTestCase {
    private struct Settings {
        var url: URL
        var member: (user: String, pass: String)
        var pwUser: (user: String, pass: String)
        var noTier: (user: String, pass: String)
    }

    private func settings() throws -> Settings {
        let env = ProcessInfo.processInfo.environment
        guard let u = env["NTFY_URL"], let url = URL(string: u),
            let mu = env["NTFY_MEMBER_USER"], let mp = env["NTFY_MEMBER_PASS"],
            let pu = env["NTFY_PW_USER"], let pp = env["NTFY_PW_PASS"],
            let tu = env["NTFY_USER"], let tp = env["NTFY_PASS"]
        else {
            if env["NTFY_REQUIRED"] == "1" { XCTFail("ntfy account settings must be set in CI") }
            throw XCTSkip("ntfy account settings not set")
        }
        return Settings(url: url, member: (mu, mp), pwUser: (pu, pp), noTier: (tu, tp))
    }

    private func client(_ s: Settings, _ auth: NtfyClient.Auth) throws -> NtfyClient {
        try NtfyClient(baseURL: s.url, auth: auth)
    }

    private func newTopic() -> String { "it-res-" + UUID().uuidString.prefix(8).lowercased() }

    private func expectStatus(_ status: Int, _ what: String, _ call: () async throws -> Void) async {
        do {
            try await call()
            XCTFail("\(what): expected HTTP \(status)")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, status, "\(what): \(e)")
        } catch {
            XCTFail("\(what): \(error)")
        }
    }

    func testReservationLifecycle() async throws {
        let s = try settings()
        let member = try client(s, .basic(username: s.member.user, password: s.member.pass))
        let anon = try client(s, .none)
        let topic = newTopic()
        addTeardownBlock { try? await member.removeReservation(topic, deleteMessages: true) }

        // Open by default.
        _ = try await anon.publish(topic: topic, "before")

        // Read-only for everyone else.
        try await member.reserveTopic(topic, everyone: .readOnly)
        var listed = try await member.account().reservations.first { $0.topic == topic }
        XCTAssertEqual(listed?.access, .readOnly)
        await expectStatus(403, "anonymous publish to a read-only reservation") {
            _ = try await anon.publish(topic: topic, "nope")
        }
        let seen = try await anon.poll(topic: topic)
        XCTAssertTrue(seen.contains { $0.message == "before" }, "everyone can still read")
        _ = try await member.publish(topic: topic, "owner")

        // Reserving again changes the access.
        try await member.reserveTopic(topic, everyone: .denyAll)
        listed = try await member.account().reservations.first { $0.topic == topic }
        XCTAssertEqual(listed?.access, .denyAll)
        await expectStatus(403, "anonymous read of a deny-all reservation") {
            _ = try await anon.poll(topic: topic)
        }

        // Removing it opens the topic again, and deleteMessages empties its cache.
        try await member.removeReservation(topic, deleteMessages: true)
        let after = try await member.account().reservations
        XCTAssertFalse(after.contains { $0.topic == topic })
        let cached = try await anon.poll(topic: topic)
        XCTAssertFalse(cached.contains { $0.message == "owner" }, "messages were deleted")
        _ = try await anon.publish(topic: topic, "after")

        // Not reserved any more.
        await expectStatus(401, "removing a reservation the user doesn't have") {
            try await member.removeReservation(topic)
        }
    }

    // Expects the member user to hold no other reservations. testReservationLifecycle removes its own, and
    // swift test runs the tests in this class one at a time.
    func testReservationRules() async throws {
        let s = try settings()
        let member = try client(s, .basic(username: s.member.user, password: s.member.pass))
        let topics = [newTopic(), newTopic(), newTopic()]
        addTeardownBlock {
            for t in topics { try? await member.removeReservation(t) }
        }

        await expectStatus(401, "user without a tier") {
            try await self.client(s, .basic(username: s.noTier.user, password: s.noTier.pass)).reserveTopic(topics[0])
        }
        await expectStatus(401, "anonymous") {
            try await self.client(s, .none).reserveTopic(topics[0])
        }

        // The tier allows two.
        try await member.reserveTopic(topics[0])
        try await member.reserveTopic(topics[1])
        await expectStatus(429, "over the tier's reservation limit") {
            try await member.reserveTopic(topics[2])
        }
        // Changing the access of one it already holds still works at the limit.
        try await member.reserveTopic(topics[0], everyone: .readOnly)
        let changed = try await member.account().reservations.first { $0.topic == topics[0] }
        XCTAssertEqual(changed?.access, .readOnly)
        let account = try await member.account()
        let stats = try XCTUnwrap(account.stats)
        XCTAssertEqual(stats.reservations, 2)
        XCTAssertEqual(stats.reservationsRemaining, 0)
    }

    func testChangePassword() async throws {
        let s = try settings()
        let (name, original) = s.pwUser
        let changed = original + "-new"
        let oldLogin = try client(s, .basic(username: name, password: original))
        let newLogin = try client(s, .basic(username: name, password: changed))
        let stillChanged = Flag()
        addTeardownBlock {
            if stillChanged.value { try? await newLogin.changePassword(current: changed, new: original) }
        }

        // A token made before the change keeps working after it.
        let token = try await oldLogin.createAccessToken(label: "it-pw", expires: .after(600))
        let viaToken = try client(s, .token(token.token))
        addTeardownBlock { try? await viaToken.deleteAccessToken() }

        await expectStatus(400, "wrong current password") {
            try await oldLogin.changePassword(current: "not-it", new: changed)
        }

        try await oldLogin.changePassword(current: original, new: changed)
        stillChanged.value = true
        await expectStatus(401, "old password after the change") { _ = try await oldLogin.account() }
        let byNewPassword = try await newLogin.account()
        XCTAssertEqual(byNewPassword.username, name)
        let byToken = try await viaToken.account()
        XCTAssertEqual(byToken.username, name)

        // From a token login, the current password is still required.
        await expectStatus(400, "token login with the wrong current password") {
            try await viaToken.changePassword(current: original, new: changed)
        }
        try await viaToken.changePassword(current: changed, new: original)
        stillChanged.value = false
        let restored = try await oldLogin.account()
        XCTAssertEqual(restored.username, name)
    }

    func testSettingsRoundTrip() async throws {
        let s = try settings()
        let member = try client(s, .basic(username: s.member.user, password: s.member.pass))

        try await member.updateSettings(
            AccountSettings(
                language: "de", dateFormat: "yyyy-MM-dd", timeFormat: "24h",
                notification: .init(minPriority: 3, deleteAfter: 86400)))
        var got = try await member.account().settings
        XCTAssertEqual(got.language, "de")
        XCTAssertEqual(got.dateFormat, "yyyy-MM-dd")
        XCTAssertEqual(got.timeFormat, "24h")
        XCTAssertEqual(got.notification?.minPriority, 3)
        XCTAssertEqual(got.notification?.deleteAfter, 86400)

        // Fields left nil stay as they were.
        try await member.updateSettings(AccountSettings(notification: .init(sound: "none")))
        got = try await member.account().settings
        XCTAssertEqual(got.language, "de")
        XCTAssertEqual(got.notification, .init(sound: "none", minPriority: 3, deleteAfter: 86400))

        // An empty string clears a text field.
        try await member.updateSettings(AccountSettings(timeFormat: ""))
        got = try await member.account().settings
        XCTAssertNil(got.timeFormat)
        XCTAssertEqual(got.dateFormat, "yyyy-MM-dd")

        await expectStatus(401, "anonymous settings change") {
            try await self.client(s, .none).updateSettings(AccountSettings(language: "en"))
        }
    }
}

/// Mutable flag a teardown block can read after the test body set it.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }
        set {
            lock.lock()
            _value = newValue
            lock.unlock()
        }
    }
}
