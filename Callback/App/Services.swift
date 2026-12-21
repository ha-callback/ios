import AVFoundation
import Foundation
import Network
import UserNotifications

/// Whether the system lets the app show notifications. The Mac rings with a
/// notification; iPhone, iPad and Vision Pro ring through CallKit, which
/// needs no notification permission, so there it's always allowed.
protocol NotificationPermission: Sendable {
    /// False only once notifications have been turned off; not asked yet
    /// counts as allowed, since the app asks at launch.
    func isAllowed() async -> Bool
}

struct SystemNotificationPermission: NotificationPermission {
    func isAllowed() async -> Bool {
        #if os(macOS)
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus != .denied
        #else
        true
        #endif
    }
}

/// Whether the app may use the microphone, and asking for it.
protocol MicrophonePermission: Sendable {
    var isGranted: Bool { get }
    /// Asked and refused: the system won't ask again, so only its Settings
    /// app can turn the microphone back on.
    var wasRefused: Bool { get }
    func request() async -> Bool
}

struct SystemMicrophonePermission: MicrophonePermission {
    var isGranted: Bool { AVAudioApplication.shared.recordPermission == .granted }
    var wasRefused: Bool { AVAudioApplication.shared.recordPermission == .denied }

    func request() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }
}

/// This device's push token (VoIP on iPhone, iPad and Vision Pro; a regular
/// device token on the Mac).
protocol PushTokenProvider: AnyObject {
    var token: String? { get }
    /// Called whenever the token changes (including to nil).
    var onTokenChange: ((String?) -> Void)? { get set }
}

/// The app's debug log (see DebugLog).
protocol DebugLogging: AnyObject, Sendable {
    /// Add a line, e.g. `log.log("call", "socket open")`.
    func log(_ category: String, _ message: String)
    var entries: [String] { get }
    func clear()
    /// The log with a header describing the app and device (no secrets).
    func export(header: [String: String]) -> String
}

/// Tells the app when the network comes back, so a registration that failed
/// while offline can be retried.
protocol NetworkMonitor: AnyObject {
    /// Called on the main thread when the network becomes usable again.
    var onReconnect: (() -> Void)? { get set }
}

final class PathNetworkMonitor: NetworkMonitor {
    var onReconnect: (() -> Void)?
    private let monitor = NWPathMonitor()
    private var wasSatisfied: Bool?

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            DispatchQueue.main.async {
                guard let self else { return }
                // Only a change from offline to online, not the first report.
                if satisfied, self.wasSatisfied == false { self.onReconnect?() }
                self.wasSatisfied = satisfied
            }
        }
        monitor.start(queue: DispatchQueue(label: "network-monitor"))
    }

    deinit { monitor.cancel() }
}
