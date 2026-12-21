#if os(macOS)
import Foundation
import SwiftDependencyInjection
import Testing
@testable import Callback

/// A call push that reaches the Mac app while it's running, whichever app is
/// in front (`application(_:didReceiveRemoteNotification:)`).
@MainActor
struct MacIncomingCallTests {
    @Test func pushWhileRunningRings() {
        let calls = makeCalls()
        defer { calls.decline() }

        calls.incomingPush(push(callID: "call-1"))

        #expect(calls.phase == .ringing)
    }

    @Test func showsWhoIsCalling() {
        let calls = makeCalls()
        defer { calls.decline() }

        calls.incomingPush(push(callID: "call-1", caller: "Sunny Villa"))

        #expect(calls.activeCaller == "Sunny Villa")
    }

    @Test func showsWhatTheCallIsAbout() {
        let calls = makeCalls()
        defer { calls.decline() }

        calls.incomingPush(push(callID: "call-1", subject: "Laundry"))

        #expect(calls.activeSubject == "Laundry")
    }

    @Test func ignoresAPushWithoutACall() {
        let calls = makeCalls()

        calls.incomingPush(["caller": "Sunny Villa"])

        #expect(calls.phase == nil)
    }

    @Test func samePushTwiceRingsOnce() async {
        let declines = Declines()
        let calls = makeCalls(declines: declines)

        calls.incomingPush(push(callID: "call-1"))
        calls.incomingPush(push(callID: "call-1"))
        calls.decline()

        // Only the decline of the one ringing call, never a "busy".
        #expect(await declines.wait(for: 1) == [Decline(callID: "call-1", reason: "declined")])
    }

    @Test func secondCallWhileRingingIsBusy() async {
        let declines = Declines()
        let calls = makeCalls(declines: declines)
        defer { calls.decline() }

        calls.incomingPush(push(callID: "call-1"))
        calls.incomingPush(push(callID: "call-2"))

        #expect(await declines.wait(for: 1) == [Decline(callID: "call-2", reason: "busy")])
    }

    // MARK: Helpers

    private func makeCalls(declines: Declines = Declines()) -> CallManager {
        let resolver = DependencyContainer.forPreview(signedIn: true, homes: [.preview])
        return CallManager(
            clients: DeclineRecordingClients(declines: declines),
            sessions: resolver.resolveRequired(), log: resolver.resolveRequired()
        )
    }

    private func push(callID: String, caller: String = "Home", subject: String? = nil) -> [AnyHashable: Any] {
        var info: [AnyHashable: Any] = ["call_id": callID, "caller": caller, "ring_timeout": 30]
        if let subject { info["subject"] = subject }
        return info
    }
}

struct Decline: Equatable {
    let callID: String
    let reason: String
}

/// Every call the Mac turned down, and why.
actor Declines {
    private(set) var all: [Decline] = []

    func record(_ decline: Decline) { all.append(decline) }

    /// The declines once there are `count` of them (or what came in 5 s).
    func wait(for count: Int) async -> [Decline] {
        let deadline = Date().addingTimeInterval(5)
        while all.count < count, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return all
    }
}

private struct DeclineRecordingClients: HomeClients {
    let declines: Declines

    func client(for homeID: String) -> HomeAssistantClient {
        DeclineRecordingClient(declines: declines)
    }
}

/// A home that can't be reached for the call itself, and records declines.
private struct DeclineRecordingClient: HomeAssistantClient {
    let declines: Declines

    func decline(callID: String, reason: String) async {
        await declines.record(Decline(callID: callID, reason: reason))
    }

    func register(voipToken: String?) async throws -> DeviceRegistration { DeviceRegistration() }
    func update(name: String?, entityID: String?) async throws -> DeviceUpdate { DeviceUpdate(name: "Mac") }
    func unregister() async {}
    func startCall() async throws -> String { "" }
    func scheduleTestCall(delay: Int) async throws {}
    func callSocketRequest(callID: String) async throws -> URLRequest { throw URLError(.notConnectedToInternet) }
    func resolve(_ path: String) async throws -> (URL, String) { throw URLError(.badURL) }
    func hasCall(_ callID: String) async -> Bool { true }
}
#endif
