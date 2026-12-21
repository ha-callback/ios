import Foundation
import Testing
@testable import Callback

/// When a call's audio starts. CallKit normally activates the audio session;
/// in the simulator the app activates it itself, so it can be activated twice.
@MainActor
struct CallAudioActivationTests {
    @Test func startsTheAudioWhenActivated() {
        let audio = FakeCallAudio()
        let session = makeSession(audio: audio)

        session.audioDidActivate()

        #expect(audio.starts == 1)
    }

    @Test func startsTheAudioOnceWhenActivatedTwice() {
        let audio = FakeCallAudio()
        let session = makeSession(audio: audio)

        session.audioDidActivate()
        session.audioDidActivate()

        #expect(audio.starts == 1)
    }

    @Test func startsTheAudioAgainAfterItWasDeactivated() {
        let audio = FakeCallAudio()
        let session = makeSession(audio: audio)

        session.audioDidActivate()
        session.audioDidDeactivate()
        session.audioDidActivate()

        #expect(audio.starts == 2)
    }

    @Test func endsTheCallWhenTheAudioCantStart() {
        let audio = FakeCallAudio(failsToStart: true)
        let session = makeSession(audio: audio)
        var ended: CallEndReason?
        session.onRemoteEnd = { ended = $0 }

        session.audioDidActivate()

        #expect(ended == .failed)
    }

    private func makeSession(audio: FakeCallAudio) -> CallSession {
        CallSession(
            uuid: UUID(), callID: "call-1", caller: "Home", client: UnreachableClient(),
            log: InMemoryDebugLog(), audio: audio
        )
    }
}

/// Counts starts instead of using a sound device.
private final class FakeCallAudio: CallAudioEngine {
    private let failsToStart: Bool
    private(set) var starts = 0

    init(failsToStart: Bool = false) {
        self.failsToStart = failsToStart
    }

    var onCapture: ((Data) -> Void)?
    var onLog: ((String) -> Void)?
    var microphoneReady: Bool { starts > 0 }

    func start() throws {
        if failsToStart { throw URLError(.cannotOpenFile) }
        starts += 1
    }

    func microphoneNeeded() {}
    func stop() {}
    func beginStream(rate: Double, channels: Int, label: String) -> Int? { nil }
    func appendStream(_ handle: Int, pcm: Data) {}
    func endStream(_ handle: Int, completion: @escaping () -> Void) { completion() }
    func play(pcm: Data, rate: Double, channels: Int, completion: @escaping () -> Void) { completion() }
    func play(file url: URL, completion: @escaping () -> Void) { completion() }
    func play(tone: Tone, completion: @escaping () -> Void) { completion() }
    func buzz() {}
    func stopPlayback() {}
}

/// A home the call can't reach (the tests never connect).
private struct UnreachableClient: HomeAssistantClient {
    func register(voipToken: String?) async throws -> DeviceRegistration { DeviceRegistration() }
    func update(name: String?, entityID: String?) async throws -> DeviceUpdate { DeviceUpdate(name: "Phone") }
    func unregister() async {}
    func startCall() async throws -> String { "" }
    func scheduleTestCall(delay: Int) async throws {}
    func decline(callID: String, reason: String) async {}
    func callSocketRequest(callID: String) async throws -> URLRequest { throw URLError(.notConnectedToInternet) }
    func resolve(_ path: String) async throws -> (URL, String) { throw URLError(.badURL) }
    func hasCall(_ callID: String) async -> Bool { false }
}
