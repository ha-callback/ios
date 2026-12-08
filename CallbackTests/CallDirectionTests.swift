import Foundation
import Testing
@testable import Callback

/// Whether this device placed a call (the Calls list's incoming / outgoing icon).
struct CallDirectionTests {
    private func record(outgoing: Bool?, trigger: String? = nil) -> CallRecord {
        CallRecord(id: UUID(), caller: "Home Assistant", startedAt: Date(timeIntervalSince1970: 0), lines: [],
                   info: trigger.map { CallInfo(trigger: $0) }, outgoing: outgoing)
    }

    @Test func callsThisDevicePlacedAreOutgoing() {
        #expect(record(outgoing: true).isOutgoing)
    }

    @Test func callsHomeAssistantPlacedAreIncoming() {
        #expect(!record(outgoing: false).isOutgoing)
    }

    @Test func olderCallsTheDevicePlacedAreOutgoing() {
        #expect(record(outgoing: nil, trigger: "app").isOutgoing)
    }

    @Test func olderCallsHomeAssistantPlacedAreIncoming() {
        #expect(!record(outgoing: nil, trigger: "callback.ask_question").isOutgoing)
    }

    @Test func olderCallsWithoutInfoAreIncoming() {
        #expect(!record(outgoing: nil).isOutgoing)
    }

    @Test func savedDirectionWinsOverTheTrigger() {
        #expect(!record(outgoing: false, trigger: "app").isOutgoing)
    }

    @Test func directionIsKeptWhenSaved() throws {
        let data = try JSONEncoder().encode(record(outgoing: true))
        #expect(try JSONDecoder().decode(CallRecord.self, from: data).outgoing == true)
    }

    @Test func olderSavedCallsLoadWithoutADirection() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record(outgoing: nil))) as! [String: Any]
        json.removeValue(forKey: "outgoing")
        let data = try JSONSerialization.data(withJSONObject: json)
        #expect(try JSONDecoder().decode(CallRecord.self, from: data).outgoing == nil)
    }
}
