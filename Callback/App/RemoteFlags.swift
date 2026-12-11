import FirebaseCore
import FirebaseRemoteConfig
import Foundation

/// Flags set in Firebase Remote Config, applied to ServiceStatus:
///
/// - `relay_outage` (Boolean): Callback's push relay is having an outage.
///
/// Fetched on launch and kept up to date while the app runs (real-time
/// updates), so flipping a flag in the Firebase console reaches open apps
/// within seconds. Off without a real Firebase config (see CrashReporting).
enum RemoteFlags {
    static let relayOutageKey = "relay_outage"

    @MainActor private static var updates: ConfigUpdateListenerRegistration?

    @MainActor
    static func start(status: ServiceStatus, log: DebugLogging) {
        guard FirebaseApp.app() != nil, updates == nil else { return }
        let config = RemoteConfig.remoteConfig()
        config.setDefaults([relayOutageKey: NSNumber(value: false)])
        let settings = RemoteConfigSettings()
        settings.minimumFetchInterval = 5 * 60
        config.configSettings = settings

        // What was fetched last time, straight away.
        apply(config, to: status, log: log)
        config.fetchAndActivate { _, error in
            if let error {
                log.log("config", "remote config fetch failed: \(error.localizedDescription)")
            }
            Task { @MainActor in apply(config, to: status, log: log) }
        }
        updates = config.addOnConfigUpdateListener { update, error in
            if let error {
                log.log("config", "remote config updates: \(error.localizedDescription)")
                return
            }
            guard update?.updatedKeys.contains(relayOutageKey) == true else { return }
            config.activate { _, _ in
                Task { @MainActor in apply(config, to: status, log: log) }
            }
        }
    }

    @MainActor
    private static func apply(_ config: RemoteConfig, to status: ServiceStatus, log: DebugLogging) {
        let outage = config.configValue(forKey: relayOutageKey).boolValue
        if outage != status.relayOutage {
            log.log("config", "relay outage: \(outage ? "yes" : "no")")
        }
        status.setRelayOutage(outage)
    }
}
