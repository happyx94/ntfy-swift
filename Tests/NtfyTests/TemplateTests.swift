import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import Ntfy

final class TemplateTests: XCTestCase {
    private func client() throws -> NtfyClient {
        try NtfyClient(baseURL: URL(string: "https://ntfy.example.com")!, session: StubProtocol.session())
    }

    private let payload = Data(#"{"status":"firing","alerts":[{"labels":{"instance":"nas01"}}]}"#.utf8)

    func testInlineSendsTemplatesAsHeadersAndPayloadAsBody() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        var m = Message(topic: "alerts", message: "ignored", title: "ignored", priority: .low, tags: ["warning"])
        m.click = URL(string: "https://grafana.example.com")
        m.sequenceID = "grafana-1"
        try await client().publish(
            m,
            template: .inline(
                title: "{{.status}}", message: "{{range .alerts}}{{.labels.instance}}\n{{end}}",
                priority: #"{{if eq .status "firing"}}5{{else}}3{{end}}"#),
            json: payload)
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.url.absoluteString, "https://ntfy.example.com/alerts")
        XCTAssertEqual(r.header("Content-Type"), "application/json")
        XCTAssertEqual(r.body, payload)
        XCTAssertEqual(r.header("X-Template"), "yes")
        XCTAssertEqual(r.header("X-Title"), "{{.status}}")
        // A line break can't go in a header as is, so it travels as an RFC 2047 word.
        let msg = "{{range .alerts}}{{.labels.instance}}\n{{end}}"
        XCTAssertEqual(r.header("X-Message"), "=?UTF-8?B?" + Data(msg.utf8).base64EncodedString() + "?=")
        XCTAssertEqual(r.header("X-Priority"), #"{{if eq .status "firing"}}5{{else}}3{{end}}"#)
        XCTAssertEqual(r.header("X-Tags"), "warning")
        XCTAssertEqual(r.header("X-Click"), "https://grafana.example.com")
        XCTAssertEqual(r.header("X-Sequence-ID"), "grafana-1")
    }

    func testInlineFallsBackToMessageFields() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        let m = Message(topic: "alerts", message: "{{.status}}", title: "Alert", priority: .high)
        try await client().publish(m, template: .inline(), json: payload)
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.header("X-Template"), "yes")
        XCTAssertEqual(r.header("X-Message"), "{{.status}}")
        XCTAssertEqual(r.header("X-Title"), "Alert")
        XCTAssertEqual(r.header("X-Priority"), "4")
    }

    func testNamedTemplate() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        try await client().publish(Message(topic: "gh"), template: .github, json: payload)
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.header("X-Template"), "github")
        XCTAssertNil(r.header("X-Message"))
        XCTAssertNil(r.header("X-Title"))
        XCTAssertEqual(r.header("Content-Type"), "application/json")
        XCTAssertEqual(Template.grafana, .named("grafana"))
        XCTAssertEqual(Template.alertmanager, .named("alertmanager"))
    }

    func testEncodablePayload() async throws {
        struct Alert: Encodable { let status: String }
        StubProtocol.reset { _ in (200, publishedOK) }
        try await client().publish(Message(topic: "a"), template: .named("my_app-2"), payload: Alert(status: "ok"))
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(String(decoding: r.body, as: UTF8.self), #"{"status":"ok"}"#)
        XCTAssertEqual(r.header("X-Template"), "my_app-2")
    }

    func testLocalChecksStopBadRequests() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        let c = try client()
        for name in ["", "../etc/passwd", "a b", "yes", "No", "1", "FALSE", "grafana.yml"] {
            await assertInvalidMessage { try await c.publish(Message(topic: "a"), template: .named(name), json: self.payload) }
        }
        await assertInvalidMessage {
            try await c.publish(Message(topic: "a"), template: .inline(), json: Data("  \n".utf8))
        }
        var withAttach = Message(topic: "a")
        withAttach.attach = URL(string: "https://example.com/f.jpg")
        await assertInvalidMessage { try await c.publish(withAttach, template: .github, json: self.payload) }
        var withName = Message(topic: "a")
        withName.filename = "f.txt"
        await assertInvalidMessage { try await c.publish(withName, template: .github, json: self.payload) }
        do {
            try await c.publish(Message(topic: "bad topic"), template: .github, json: payload)
            XCTFail("expected invalidTopic")
        } catch NtfyError.invalidTopic {}
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testNamedTemplateSendsMessageFieldsAsFallbacks() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        try await client().publish(
            Message(topic: "gh", message: "fallback", title: "Repo", priority: .high), template: .github, json: payload)
        let r = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(r.header("X-Template"), "github")
        XCTAssertEqual(r.header("X-Title"), "Repo")
        XCTAssertEqual(r.header("X-Message"), "fallback")
        XCTAssertEqual(r.header("X-Priority"), "4")
    }

    func testStringJSONIsSentAsIs() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        let c = try client()
        try await c.publish(Message(topic: "a"), template: .inline(message: "{{.a}}"), json: #"{"a":1}"#)
        XCTAssertEqual(String(decoding: try XCTUnwrap(StubProtocol.requests.last).body, as: UTF8.self), #"{"a":1}"#)
        // A JSON fragment is valid for the server too.
        try await c.publish(Message(topic: "a"), template: .inline(message: "{{.}}"), json: #""ok""#)
        XCTAssertEqual(String(decoding: try XCTUnwrap(StubProtocol.requests.last).body, as: UTF8.self), #""ok""#)
    }

    func testNonUTF8PayloadIsRejected() async throws {
        StubProtocol.reset { _ in (200, publishedOK) }
        await assertInvalidMessage {
            try await self.client().publish(Message(topic: "a"), template: .inline(), json: Data([0x7B, 0xFF, 0x7D]))
        }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    private func assertInvalidMessage(
        _ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await body()
            XCTFail("expected invalidMessage", file: file, line: line)
        } catch NtfyError.invalidMessage {
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }
}
