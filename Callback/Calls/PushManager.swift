import Foundation
#if os(macOS)
import AppKit
#else
import PushKit
#endif

/// Where this device's push token comes from.
///
/// iPhone, iPad and Vision Pro use PushKit VoIP pushes, which ring through
/// CallKit. Native macOS has neither, so the Mac uses a normal (time-sensitive)
/// APNs notification with Answer / Decline buttons instead.
final class PushManager: NSObject {
    static let shared = PushManager()

    private(set) var token: String? {
        didSet { onTokenChange?(token) }
    }
    var onTokenChange: ((String?) -> Void)?

    /// Platform reported to Home Assistant.
    static var platform: String {
        #if os(macOS)
        return "macos"
        #elseif os(visionOS)
        return "visionos"
        #else
        return "ios"
        #endif
    }

    /// How the relay has to ring this device ("ios" = VoIP push).
    static var relayPlatform: String {
        #if os(macOS)
        return "macos"
        #else
        return "ios"
        #endif
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    #if os(macOS)
    func start() {
        NSApplication.shared.registerForRemoteNotifications()
    }

    func didRegister(deviceToken: Data) {
        token = Self.hex(deviceToken)
        DebugLog.shared.log("push", "device token received (\(deviceToken.count) bytes)")
    }

    func didFailToRegister(_ error: Error) {
        DebugLog.shared.log("push", "remote notification registration failed: \(error.localizedDescription)")
    }
    #else
    private let registry = PKPushRegistry(queue: .main)

    func start() {
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
    }
    #endif
}

#if !os(macOS)
extension PushManager: PKPushRegistryDelegate {
    func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
        token = Self.hex(credentials.token)
        DebugLog.shared.log("push", "VoIP token received (\(credentials.token.count) bytes, sandbox=\(APSEnvironment.isSandbox))")
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        token = nil
        DebugLog.shared.log("push", "VoIP token invalidated")
    }

    /// iOS requires every VoIP push to be reported to CallKit before
    /// `completion`, or it stops delivering them.
    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
                      for type: PKPushType, completion: @escaping () -> Void) {
        CallManager.shared.reportIncomingCall(payload: payload.dictionaryPayload, completion: completion)
    }
}
#endif
