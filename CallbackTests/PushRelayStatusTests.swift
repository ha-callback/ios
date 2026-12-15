import Foundation
import SwiftDependencyInjection
import Testing
@testable import Callback

/// The "Push relay" row on a home's page.
@MainActor
struct PushRelayStatusTests {
    @Test func showsTheRelayInUse() {
        let status = HomeStatus(relayHost: "callback-relay.example.com", registered: true)
        #expect(status.relayText == "callback-relay.example.com")
    }

    @Test func saysWhenHomeAssistantSendsCallsItself() {
        let status = HomeStatus(relayHost: nil, registered: true)
        #expect(status.relayText == "None: Home Assistant sends calls itself")
    }

    @Test func showsNothingBeforeRegistering() {
        #expect(HomeStatus().relayText == nil)
    }

    @Test func registeringShowsTheRelayHomeAssistantGave() async {
        let resolver = DependencyContainer.forPreview(signedIn: true, homes: [.preview])
        let state = AppState(resolver)
        await state.register()
        #expect(state.status(of: .preview).relayText == "callback-relay.clouddotdot.com")
    }
}
