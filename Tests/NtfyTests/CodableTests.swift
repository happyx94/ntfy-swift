import Foundation
import XCTest

@testable import Ntfy

final class CodableTests: XCTestCase {
    private let serverJSON = #"""
        {"id":"sPs71M8A2T","time":1700000000,"expires":1700043200,"event":"message","topic":"backups",
        "sequence_id":"nightly","message":"**Done** in 4m","title":"nas01","tags":["white_check_mark","cd"],
        "priority":4,"click":"https://example.com/log","icon":"https://example.com/i.png",
        "actions":[{"action":"view","label":"Open","url":"https://example.com/v","clear":true},
        {"action":"http","label":"Ack","url":"https://example.com/ack","method":"PUT","headers":{"X-A":"1"},"body":"ok"},
        {"action":"broadcast","label":"Tasker","intent":"io.example.ACTION","extras":{"cmd":"run"}},
        {"action":"copy","label":"Copy","value":"123456"},
        {"action":"future","label":"New","url":"https://example.com/n","color":"red"}],
        "attachment":{"name":"log.txt","url":"https://example.com/file/log.txt","type":"text/plain; charset=utf-8",
        "size":2048,"expires":1700010800},"content_type":"text/markdown"}
        """#

    func testEventRoundTripsThroughJSON() throws {
        let e = try JSONDecoder().decode(Event.self, from: json(serverJSON))
        XCTAssertEqual(e.actions.count, 5)
        XCTAssertEqual(e.actions.last, .other(type: "future", label: "New", fields: ["url": "https://example.com/n", "color": "red"]))
        let data = try JSONEncoder().encode(e)
        XCTAssertEqual(try JSONDecoder().decode(Event.self, from: data), e)
    }

    func testEncodingUsesTheServerFormat() throws {
        let e = try JSONDecoder().decode(Event.self, from: json(serverJSON))
        let ours = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(e)) as? NSDictionary)
        let theirs = try XCTUnwrap(JSONSerialization.jsonObject(with: json(serverJSON)) as? NSDictionary)
        XCTAssertEqual(ours, theirs)
    }

    func testMinimalEventLeavesEmptyFieldsOut() throws {
        let e = Event(id: "k1", time: Date(timeIntervalSince1970: 1_700_000_000.9), event: .keepalive, topic: "t")
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(e)) as? [String: Any])
        XCTAssertEqual(Set(o.keys), ["id", "time", "event", "topic"])
        XCTAssertEqual(o["time"] as? Int, 1_700_000_000, "times are whole Unix seconds, rounded down")
        XCTAssertEqual(o["event"] as? String, "keepalive")
    }

    func testHandBuiltEventDropsFractionsSoItRoundTrips() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000.75)
        let e = Event(
            id: "a", time: now, expires: now, topic: "t",
            attachment: Attachment(name: "f", expires: now))
        XCTAssertEqual(e.time, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(e)), e)
    }

    func testUnknownEventTypeKeepsItsName() throws {
        let e = Event(id: "x", time: Date(timeIntervalSince1970: 5), event: .unknown("something_new"), topic: "t")
        let back = try JSONDecoder().decode(Event.self, from: JSONEncoder().encode(e))
        XCTAssertEqual(back.event, .unknown("something_new"))
        XCTAssertEqual(back, e)
    }

    func testActionsRoundTrip() throws {
        let actions: [Action] = [
            .view(label: "Open", url: URL(string: "https://example.com")!),
            .http(label: "Off", url: URL(string: "https://example.com/off")!, method: "POST", headers: ["A": "b"], body: "{}", clear: true),
            .broadcast(label: "B", intent: nil, extras: ["k": "v"]),
            .copy(label: "C", value: "v", clear: true),
            .other(type: "later", label: "L", fields: ["x": "1"]),
        ]
        XCTAssertEqual(try JSONDecoder().decode([Action].self, from: JSONEncoder().encode(actions)), actions)
        // Publishing still refuses action types the server may not know.
        XCTAssertThrowsError(try actions[4].jsonObject())
    }

    func testOtherActionCantOverrideItsTypeOrLabel() throws {
        let a = Action.other(type: "later", label: "L", fields: ["action": "view", "label": "X", "y": "2"])
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: String])
        XCTAssertEqual(o, ["action": "later", "label": "L", "y": "2"])
    }

    func testBufferingPolicyIsAtLeastOne() {
        XCTAssertEqual(SubscribeOptions().buffering, .unbounded)
        if case .bufferingNewest(let n) = SubscribeOptions(buffering: .newest(0)).bufferingPolicy {
            XCTAssertEqual(n, 1)
        } else {
            XCTFail("expected bufferingNewest")
        }
        if case .bufferingOldest(let n) = SubscribeOptions(buffering: .oldest(-3)).bufferingPolicy {
            XCTAssertEqual(n, 1)
        } else {
            XCTFail("expected bufferingOldest")
        }
    }
}
