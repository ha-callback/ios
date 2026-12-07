import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Calls to the Callback integration's HTTP API.
protocol HomeAssistantClient: Sendable {
    /// Add or update this device in Home Assistant, with its push token.
    /// Add or update this device in Home Assistant. A push relay that can't
    /// be reached doesn't stop it: the device is added without push details.
    func register(voipToken: String?) async throws -> DeviceRegistration
    func unregister() async
    /// Start a call to Home Assistant from the app; returns the call id.
    func startCall() async throws -> String
    func decline(callID: String, reason: String) async
    func callSocketRequest(callID: String) async throws -> URLRequest
    /// Absolute URL for a path Home Assistant sent us (e.g. a media URL),
    /// and the access token to fetch it with.
    func resolve(_ path: String) async throws -> (URL, String)
}

/// How a registration went.
struct DeviceRegistration: Equatable {
    /// The push relay Home Assistant asked for, if any.
    var relayURL: URL?
    /// Why the relay couldn't be used; the device was added without push.
    var relayError: String?
    /// This phone's assist satellite entity in Home Assistant (what actions
    /// target), once Home Assistant has added it.
    var entityID: String?
}

struct LiveHomeAssistantClient: HomeAssistantClient {
    let sessions: SessionStore
    let relay: RelayService
    let settings: DeviceSettings

    func register(voipToken: String?) async throws -> DeviceRegistration {
        let s = try await sessions.validSession()
        var result = DeviceRegistration()
        var body: [String: Any] = [
            "device_id": DeviceInfo.deviceID,
            "name": settings.deviceName,
            "platform": PushManager.platform,
            "manufacturer": "Apple",
            "model": DeviceInfo.deviceType,
            "model_id": DeviceInfo.modelIdentifier,
            "os_version": DeviceInfo.osVersion,
            "app_version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
            "sandbox": APSEnvironment.isSandbox,
        ]
        if let voipToken {
            if let relayURL = await relayURL(s) {
                // Home Assistant rings us through the relay.
                result.relayURL = relayURL
                do {
                    let registration = try await relay.registration(
                        relayURL: relayURL, pushToken: voipToken,
                        sandbox: APSEnvironment.isSandbox, platform: PushManager.relayPlatform
                    )
                    body["push_url"] = registration.pushURL
                    body["relay_token"] = registration.relayToken
                } catch {
                    // Still add the device; push starts working on a later
                    // registration once the relay answers.
                    result.relayError = error.localizedDescription
                }
            } else {
                // Home Assistant pushes directly with its own key (on macOS
                // this is the regular device token, not a VoIP one).
                body["voip_token"] = voipToken
            }
        }
        let reply = try await HTTP.send(
            s.baseURL.appending(path: "api/callback/devices"), json: body, bearer: s.accessToken
        ) as? [String: Any]
        result.entityID = reply?["entity_id"] as? String
        return result
    }

    /// The relay Home Assistant wants us to use; it only sends one when it
    /// can't push to us directly. Nil if it couldn't be asked.
    private func relayURL(_ s: HASession) async -> URL? {
        let reply = try? await HTTP.send(
            s.baseURL.appending(path: "api/callback/devices"), method: "GET", bearer: s.accessToken
        ) as? [String: Any]
        guard let text = reply?["relay_url"] as? String, let url = URL(string: text),
              url.scheme == "https" else { return nil }
        return url
    }

    func unregister() async {
        guard let s = try? await sessions.validSession() else { return }
        _ = try? await HTTP.send(
            s.baseURL.appending(path: "api/callback/devices/\(DeviceInfo.deviceID)"),
            method: "DELETE", bearer: s.accessToken
        )
    }

    func startCall() async throws -> String {
        let s = try await sessions.validSession()
        do {
            let result = try await HTTP.send(
                s.baseURL.appending(path: "api/callback/calls"),
                json: ["device_id": DeviceInfo.deviceID], bearer: s.accessToken
            ) as? [String: Any]
            guard let callID = result?["call_id"] as? String else {
                throw HTTPError(status: 0, message: "Unexpected response")
            }
            return callID
        } catch let error as HTTPError where error.status == 404 && error.message == "Unknown device" {
            throw HTTPError(status: 404, message:
                "this device isn't registered with Home Assistant. Reopen the app to register it, then try again")
        } catch let error as HTTPError where error.status == 404 || error.status == 405 {
            throw HTTPError(status: error.status, message:
                "update the Callback integration in Home Assistant (0.5.0 or newer), then open this app again")
        }
    }

    func decline(callID: String, reason: String) async {
        guard let s = try? await sessions.validSession() else { return }
        var comps = URLComponents(
            url: s.baseURL.appending(path: "api/callback/calls/\(callID)/decline"),
            resolvingAgainstBaseURL: false
        )!
        comps.queryItems = [URLQueryItem(name: "reason", value: reason)]
        _ = try? await HTTP.send(comps.url!, bearer: s.accessToken)
    }

    func callSocketRequest(callID: String) async throws -> URLRequest {
        let s = try await sessions.validSession()
        var comps = URLComponents(
            url: s.baseURL.appending(path: "api/callback/calls/\(callID)/ws"),
            resolvingAgainstBaseURL: false
        )!
        comps.scheme = comps.scheme == "https" ? "wss" : "ws"
        var req = URLRequest(url: comps.url!, timeoutInterval: 20)
        req.setValue("Bearer \(s.accessToken)", forHTTPHeaderField: "Authorization")
        return req
    }

    func resolve(_ path: String) async throws -> (URL, String) {
        let s = try await sessions.validSession()
        if let url = URL(string: path), url.scheme != nil { return (url, s.accessToken) }
        return (URL(string: path, relativeTo: s.baseURL)!.absoluteURL, s.accessToken)
    }
}

/// Settings the user can change about this device.
protocol DeviceSettings: AnyObject, Sendable {
    /// The device's name in Home Assistant.
    var deviceName: String { get set }
    /// Whether calls with Home Assistant show in the Phone app's Recents.
    var showsCallsInRecents: Bool { get set }
    /// Whether each call's audio is kept, to play back from Calls.
    var savesCallAudio: Bool { get set }
}

final class UserDefaultsDeviceSettings: DeviceSettings, @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var deviceName: String {
        get { defaults.string(forKey: "device_name") ?? DeviceInfo.defaultDeviceName }
        set { defaults.set(newValue, forKey: "device_name") }
    }

    var showsCallsInRecents: Bool {
        get { defaults.object(forKey: "shows_calls_in_recents") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "shows_calls_in_recents") }
    }

    var savesCallAudio: Bool {
        get { defaults.object(forKey: "saves_call_audio") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "saves_call_audio") }
    }
}

/// Facts about this device and install, as reported to Home Assistant.
enum DeviceInfo {
    /// Stable id for this install, used as the Home Assistant device id.
    static var deviceID: String {
        if let data = Keychain.load("device_id"), let id = String(data: data, encoding: .utf8) {
            return id
        }
        let id = UUID().uuidString.lowercased()
        Keychain.save(Data(id.utf8), for: "device_id")
        return id
    }

    static var defaultDeviceName: String {
        #if os(macOS)
        return Host.current().localizedName ?? "Mac"
        #else
        return UIDevice.current.name
        #endif
    }

    /// e.g. "iPhone (iPhone16,1), iOS 26.1", for the debug log header.
    static var deviceDescription: String {
        "\(deviceType) (\(modelIdentifier)), \(osVersion)"
    }

    /// Readable device type shown in Home Assistant.
    static var deviceType: String {
        #if os(macOS)
        return "Mac"
        #elseif os(visionOS)
        return "Apple Vision Pro"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    /// e.g. "iOS 26.1", "iPadOS 26.1", "macOS 26.1", "visionOS 26.1".
    static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var number = "\(v.majorVersion).\(v.minorVersion)"
        if v.patchVersion > 0 { number += ".\(v.patchVersion)" }
        #if os(macOS)
        let name = "macOS"
        #elseif os(visionOS)
        let name = "visionOS"
        #else
        let name = UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        #endif
        return "\(name) \(number)"
    }

    /// e.g. "iPhone16,1", "iPad14,3", "RealityDevice14,1", "Mac15,6".
    static var modelIdentifier: String {
        #if os(macOS)
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(cString: model)
        #else
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        #endif
    }
}

/// Which APNs environment this build's push tokens belong to. Xcode builds
/// use the sandbox; TestFlight and App Store builds use production.
enum APSEnvironment {
    static let isSandbox: Bool = {
        #if os(macOS)
        let url: URL? = Bundle.main.bundleURL.appending(path: "Contents/embedded.provisionprofile")
        let key = "com.apple.developer.aps-environment"
        #else
        let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        let key = "aps-environment"
        #endif
        guard let url,
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<plist"),
              let end = text.range(of: "</plist>"),
              let plist = try? PropertyListSerialization.propertyList(
                  from: Data(text[start.lowerBound..<end.upperBound].utf8), format: nil
              ) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any]
        else { return false }  // no profile: App Store build
        return entitlements[key] as? String == "development"
    }()
}
