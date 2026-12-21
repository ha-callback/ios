import Foundation
import SwiftDependencyInjection
import Testing
@testable import Callback

/// Settings swaps "Allow microphone" for "Open Settings" once the microphone
/// has been refused, since the system won't ask again.
@MainActor
struct MicrophoneRefusedTests {
    @Test func notYetAskedStillOffersToAsk() {
        let state = appState(SwitchableMicrophone(granted: false, refused: false))

        #expect(!state.microphoneRefused)
    }

    @Test func refusedOffersTheSettingsApp() {
        let state = appState(SwitchableMicrophone(granted: false, refused: true))

        #expect(state.microphoneRefused)
    }

    @Test func refusingWhenAskedOffersTheSettingsApp() async {
        let microphone = SwitchableMicrophone(granted: false, refused: false)
        let state = appState(microphone)

        microphone.refuseWhenAsked()
        await state.requestMicrophone()

        #expect(state.microphoneRefused)
    }

    @Test func turnedOnInTheSettingsAppClearsIt() async {
        let microphone = SwitchableMicrophone(granted: false, refused: true)
        let state = appState(microphone)

        microphone.turnOnInSettings()
        await state.refreshPermissions()

        #expect(!state.microphoneRefused)
        #expect(state.microphoneAllowed)
    }

    private func appState(_ microphone: SwitchableMicrophone) -> AppState {
        let resolver = DependencyContainer.forPreview(signedIn: true)
        resolver.register(MicrophonePermission.self, registration: .singleton) { microphone }
        return AppState(resolver)
    }
}

/// A microphone permission the test can change, as the system would.
private final class SwitchableMicrophone: MicrophonePermission, @unchecked Sendable {
    private let lock = NSLock()
    private var granted: Bool
    private var refused: Bool
    private var refuseNextAsk = false

    init(granted: Bool, refused: Bool) {
        self.granted = granted
        self.refused = refused
    }

    var isGranted: Bool { lock.withLock { granted } }
    var wasRefused: Bool { lock.withLock { refused } }

    func refuseWhenAsked() { lock.withLock { refuseNextAsk = true } }

    func turnOnInSettings() { lock.withLock { granted = true; refused = false } }

    func request() async -> Bool {
        lock.withLock {
            if refuseNextAsk { refused = true }
            return granted
        }
    }
}
