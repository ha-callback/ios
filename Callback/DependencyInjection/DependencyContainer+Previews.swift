import Foundation
import SwiftDependencyInjection

extension DependencyContainer {
    /// For SwiftUI previews: the app's container with in-memory services, so
    /// nothing touches the network, the keychain, push or the microphone.
    static func forPreview(
        signedIn: Bool = true,
        microphoneAllowed: Bool = true,
        microphoneRefused: Bool = false,
        notificationsAllowed: Bool = true,
        registrationFails: Bool = false,
        logLines: [String] = InMemoryDebugLog.sampleLines,
        callHistory: [CallRecord] = CallRecord.previewHistory,
        relayOutage: Bool = false,
        homes: [Home] = [.preview]
    ) -> DependencyContainer {
        let resolver = DependencyContainer.forApp()
        resolver.register(DebugLogging.self, registration: .singleton) {
            InMemoryDebugLog(lines: logLines)
        }
        resolver.register(LoginService.self, registration: .singleton) {
            StubLoginService()
        }
        resolver.register(SessionStore.self, registration: .singleton) {
            InMemorySessionStore(homes: signedIn ? homes : [])
        }
        resolver.register(RelayService.self, registration: .singleton) {
            RelayClient()
        }
        resolver.register(DeviceSettings.self, registration: .singleton) {
            InMemoryDeviceSettings(deviceName: "Preview iPhone")
        }
        resolver.register(MicrophonePermission.self, registration: .singleton) {
            FixedMicrophonePermission(isGranted: microphoneAllowed, wasRefused: microphoneRefused)
        }
        resolver.register(NotificationPermission.self, registration: .singleton) {
            FixedNotificationPermission(allowed: notificationsAllowed)
        }
        resolver.register(HomeClients.self, registration: .singleton) {
            StubHomeClients(registrationFails: registrationFails)
        }
        resolver.register(NetworkMonitor.self, registration: .singleton) {
            StubNetworkMonitor()
        }
        resolver.register(PushTokenProvider.self, registration: .singleton) {
            StubPushTokenProvider(token: "preview-push-token")
        }
        resolver.register(CallHistoryStore.self, registration: .singleton) {
            InMemoryCallHistoryStore(records: callHistory)
        }
        resolver.register(CallAudioStore.self, registration: .singleton) {
            InMemoryCallAudioStore()
        }
        resolver.register(ServiceStatus.self, registration: .singleton) {
            MainActor.assumeIsolated { ServiceStatus(relayOutage: relayOutage) }
        }
        return resolver
    }
}
