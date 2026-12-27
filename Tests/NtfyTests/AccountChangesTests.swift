import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import Ntfy

final class AccountChangesTests: XCTestCase {
    private func client(_ auth: NtfyClient.Auth = .basic(username: "phil", password: "pw")) throws -> NtfyClient {
        try NtfyClient(baseURL: URL(string: "https://ntfy.example.com/sub/")!, auth: auth, session: StubProtocol.session())
    }

    private func body(_ r: StubProtocol.Recorded) -> NSDictionary {
        ((try? JSONSerialization.jsonObject(with: r.body)) as? NSDictionary) ?? [:]
    }

    private let ok = json(#"{"success":true}"#)

    func testReserveTopic() async throws {
        let ok = self.ok
        StubProtocol.reset { _ in (200, ok) }
        let c = try client()
        try await c.reserveTopic("backups")
        var r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account/reservation")
        XCTAssertEqual(r.header("Content-Type"), "application/json")
        XCTAssertEqual(body(r), ["topic": "backups", "everyone": "deny-all"] as NSDictionary)

        try await c.reserveTopic("backups", everyone: .readOnly)
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(body(r), ["topic": "backups", "everyone": "read-only"] as NSDictionary)
    }

    func testReserveTopicErrors() async throws {
        StubProtocol.reset { _ in
            (409, json(#"{"code":40902,"http":409,"error":"conflict: access control entry for topic or topic pattern already exists"}"#))
        }
        let c = try client()
        do {
            try await c.reserveTopic("taken")
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 409)
            if case .server(_, let code, _, _) = e { XCTAssertEqual(code, 40902) } else { XCTFail("\(e)") }
        }

        StubProtocol.reset { _ in (200, json("{}")) }
        for bad in ["", "has space", "a/b", String(repeating: "x", count: 65), "ünicode"] {
            do {
                try await c.reserveTopic(bad)
                XCTFail("\(bad) should be rejected")
            } catch NtfyError.invalidTopic {
            }
            do {
                try await c.removeReservation(bad)
                XCTFail("\(bad) should be rejected")
            } catch NtfyError.invalidTopic {
            }
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty, "bad names never leave the process")
    }

    func testRemoveReservation() async throws {
        let ok = self.ok
        StubProtocol.reset { _ in (200, ok) }
        let c = try client()
        try await c.removeReservation("backups")
        var r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "DELETE")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account/reservation/backups")
        XCTAssertNil(r.header("X-Delete-Messages"))

        try await c.removeReservation("backups", deleteMessages: true)
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.header("X-Delete-Messages"), "true")
    }

    func testAccessValues() {
        XCTAssertEqual(Account.Reservation.Access.allCases.map(\.rawValue), ["read-write", "read-only", "write-only", "deny-all"])
        XCTAssertEqual(Account.Reservation(topic: "t", everyone: "read-only").access, .readOnly)
        XCTAssertNil(Account.Reservation(topic: "t", everyone: "something-new").access)
    }

    func testChangePassword() async throws {
        let ok = self.ok
        StubProtocol.reset { _ in (200, ok) }
        try await client(.token("tk_own")).changePassword(current: "old pw", new: "néw pw")
        let r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account/password")
        XCTAssertEqual(r.header("Content-Type"), "application/json")
        XCTAssertEqual(body(r), ["password": "old pw", "new_password": "néw pw"] as NSDictionary)

        StubProtocol.reset { _ in
            (400, json(#"{"code":40026,"http":400,"error":"invalid request: password confirmation is not correct"}"#))
        }
        do {
            try await client().changePassword(current: "wrong", new: "x")
            XCTFail("expected an error")
        } catch let e as NtfyError {
            XCTAssertEqual(e.status, 400)
            if case .server(_, let code, _, _) = e { XCTAssertEqual(code, 40026) } else { XCTFail("\(e)") }
        }
    }

    func testUpdateSettingsSendsOnlySetFields() async throws {
        let ok = self.ok
        StubProtocol.reset { _ in (200, ok) }
        let c = try client()
        try await c.updateSettings(AccountSettings(language: "de"))
        var r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(r.method, "PATCH")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/sub/v1/account/settings")
        XCTAssertEqual(body(r), ["language": "de"] as NSDictionary)

        try await c.updateSettings(
            AccountSettings(
                dateFormat: "yyyy-MM-dd", timeFormat: "24h",
                notification: .init(sound: "none", minPriority: 3, deleteAfter: 86400)))
        r = try XCTUnwrap(StubProtocol.requests.last)
        XCTAssertEqual(
            body(r),
            [
                "date_format": "yyyy-MM-dd", "time_format": "24h",
                "notification": ["sound": "none", "min_priority": 3, "delete_after": 86400],
            ] as NSDictionary)
    }

    func testAccountReadsSettings() throws {
        let a = try JSONDecoder().decode(
            Account.self,
            from: json(
                #"""
                {"username":"phil","role":"user","language":"en","date_format":"","time_format":"12h",
                 "notification":{"sound":"ding","min_priority":2,"delete_after":0}}
                """#))
        XCTAssertEqual(
            a.settings,
            AccountSettings(
                language: "en", timeFormat: "12h", notification: .init(sound: "ding", minPriority: 2, deleteAfter: 0)))

        let anon = try JSONDecoder().decode(Account.self, from: json(#"{"username":"*","role":"anonymous"}"#))
        XCTAssertEqual(anon.settings, AccountSettings())
    }
}
