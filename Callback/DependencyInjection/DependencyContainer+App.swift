import Foundation
import SwiftDependencyInjection

extension DependencyContainer {
    /// For the app.
    static func forApp() -> DependencyContainer {
        let resolver = DependencyContainer()

        resolver.register(DebugLogging.self, registration: .singleton) {
            DebugLog.shared
        }
        resolver.register(LoginService.self, registration: .singleton) {
            LoginAPI()
        }
        resolver.register(SessionStore.self, registration: .singleton) { [unowned resolver] in
            HomeStore(
                login: resolver.resolveRequired(),
                legacyDeviceName: resolver.resolveRequired(DeviceSettings.self).deviceName
            )
        }
        resolver.register(RelayService.self, registration: .singleton) {
            RelayClient()
        }
        resolver.register(DeviceSettings.self, registration: .singleton) {
            UserDefaultsDeviceSettings()
        }
        resolver.register(MicrophonePermission.self, registration: .singleton) {
            SystemMicrophonePermission()
        }
        resolver.register(NotificationPermission.self, registration: .singleton) {
            SystemNotificationPermission()
        }
        resolver.register(NetworkMonitor.self, registration: .singleton) {
            PathNetworkMonitor()
        }
        resolver.register(HomeClients.self, registration: .singleton) { [unowned resolver] in
            LiveHomeClients(sessions: resolver.resolveRequired(), relay: resolver.resolveRequired())
        }
        resolver.register(CallManager.self, registration: .singleton) { [unowned resolver] in
            #if os(macOS)
            CallManager(
                clients: resolver.resolveRequired(), sessions: resolver.resolveRequired(),
                log: resolver.resolveRequired()
            )
            #else
            CallManager(
                clients: resolver.resolveRequired(), sessions: resolver.resolveRequired(),
                settings: resolver.resolveRequired(), log: resolver.resolveRequired()
            )
            #endif
        }
        resolver.register(PushManager.self, registration: .singleton) { [unowned resolver] in
            #if os(macOS)
            PushManager(log: resolver.resolveRequired())
            #else
            PushManager(calls: resolver.resolveRequired(), log: resolver.resolveRequired())
            #endif
        }
        resolver.register(PushTokenProvider.self, registration: .singleton) { [unowned resolver] in
            resolver.resolveRequired(PushManager.self)
        }
        resolver.register(CallHistoryStore.self, registration: .singleton) {
            FileCallHistoryStore()
        }
        resolver.register(CallAudioStore.self, registration: .singleton) {
            FileCallAudioStore()
        }
        resolver.register(CallHistory.self, registration: .singleton) { [unowned resolver] in
            MainActor.assumeIsolated { CallHistory(resolver) }
        }
        resolver.register(ServiceStatus.self, registration: .singleton) {
            MainActor.assumeIsolated { ServiceStatus() }
        }
        resolver.register(AppState.self, registration: .singleton) { [unowned resolver] in
            // Resolved by views, on the main thread.
            MainActor.assumeIsolated { AppState(resolver) }
        }
        return resolver
    }

    /// True while Xcode renders SwiftUI previews.
    static var isRunningForPreviews: Bool {
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }

    /// The container for how the app was launched.
    static func forCurrentProcess() -> DependencyContainer {
        isRunningForPreviews ? .forPreview() : .forApp()
    }
}
