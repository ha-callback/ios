import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Calls to one home's Callback integration (its HTTP API).
protocol HomeAssistantClient: Sendable {
    /// Add or update this device in Home Assistant, with its push token. A
    /// push relay that can't be reached doesn't stop it: the device is added
    /// without push details.
    func register(voipToken: String?) async throws -> DeviceRegistration
    /// Rename this device, or change its assist satellite's entity id.
    func update(name: String?, entityID: String?) async throws -> DeviceUpdate
    func unregister() async
    /// Start a call to Home Assistant from the app; returns the call id.
    func startCall() async throws -> String
    /// Ask Home Assistant to ring this device with a test call after `delay`
    /// seconds (integration 1.1+). A new request replaces a waiting one.
    func scheduleTestCall(delay: Int) async throws
    func decline(callID: String, reason: String) async
    func callSocketRequest(callID: String) async throws -> URLRequest
    /// Absolute URL for a path Home Assistant sent us (e.g. a media URL),
    /// and the access token to fetch it with.
    func resolve(_ path: String) async throws -> (URL, String)
    /// This home is placing `callID` (for a push that doesn't say which home).
    func hasCall(_ callID: String) async -> Bool
}

/// Hands out a client for each home.
protocol HomeClients: Sendable {
    func client(for homeID: String) -> HomeAssistantClient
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
    /// Home Assistant's instance id (integration 0.17+).
    var homeID: String?
    /// The home's name (integration 0.17+).
    var homeName: String?
    /// Who this device is signed in as (integration 0.17+).
    var userName: String?
}

/// The device after a rename.
struct DeviceUpdate: Equatable {
    var name: String
    var entityID: String?
}

struct LiveHomeClients: HomeClients {
    let sessions: SessionStore
    let relay: RelayService

    func client(for homeID: String) -> HomeAssistantClient {
        LiveHomeAssistantClient(homeID: homeID, sessions: sessions, relay: relay)
    }
}

struct LiveHomeAssistantClient: HomeAssistantClient {
    let homeID: String
    let sessions: SessionStore
    let relay: RelayService

    private func session() async throws -> HASession {
        try await sessions.validSession(for: homeID)
    }

    func register(voipToken: String?) async throws -> DeviceRegistration {
        let s = try await session()
        let deviceName = await sessions.homes.first { $0.id == homeID }?.deviceName ?? DeviceInfo.defaultDeviceName
        var result = DeviceRegistration()
        var body: [String: Any] = [
            "device_id": DeviceInfo.deviceID,
            "name": deviceName,
            "platform": PushManager.platform,
            "manufacturer": "Apple",
            "model": DeviceInfo.deviceType,
            "model_id": DeviceInfo.modelIdentifier,
            "os_version": DeviceInfo.osVersion,
            "app_version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
            "sandbox": APSEnvironment.isSandbox,
        ]
        let info = await homeInfo(s)
        result.homeID = info?["home_id"] as? String
        result.homeName = info?["home_name"] as? String
        result.userName = info?["user_name"] as? String
        if let voipToken {
            if let relayURL = Self.relayURL(info) {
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

    /// What `GET /api/callback/devices` says about this home: its id, name,
    /// who we're signed in as and the relay to use. Nil if it couldn't be asked.
    private func homeInfo(_ s: HASession) async -> [String: Any]? {
        try? await HTTP.send(
            s.baseURL.appending(path: "api/callback/devices"), method: "GET", bearer: s.accessToken
        ) as? [String: Any]
    }

    /// The relay Home Assistant wants us to use; it only sends one when it
    /// can't push to us directly.
    private static func relayURL(_ info: [String: Any]?) -> URL? {
        guard let text = info?["relay_url"] as? String, let url = URL(string: text),
              url.scheme == "https" else { return nil }
        return url
    }

    func update(name: String?, entityID: String?) async throws -> DeviceUpdate {
        let s = try await session()
        var body: [String: Any] = [:]
        if let name { body["name"] = name }
        if let entityID { body["entity_id"] = entityID }
        do {
            let reply = try await HTTP.send(
                s.baseURL.appending(path: "api/callback/devices/\(DeviceInfo.deviceID)"),
                method: "PATCH", json: body, bearer: s.accessToken
            ) as? [String: Any]
            return DeviceUpdate(
                name: reply?["name"] as? String ?? name ?? "",
                entityID: reply?["entity_id"] as? String
            )
        } catch let error as HTTPError where error.status == 405 {
            throw HTTPError(status: 405, message:
                "update the Callback integration in Home Assistant (0.17.0 or newer) to change this here")
        }
    }

    func unregister() async {
        guard let s = try? await session() else { return }
        _ = try? await HTTP.send(
            s.baseURL.appending(path: "api/callback/devices/\(DeviceInfo.deviceID)"),
            method: "DELETE", bearer: s.accessToken
        )
    }

    func startCall() async throws -> String {
        let s = try await session()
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

    func scheduleTestCall(delay: Int) async throws {
        let s = try await session()
        do {
            _ = try await HTTP.send(
                s.baseURL.appending(path: "api/callback/devices/\(DeviceInfo.deviceID)/test_call"),
                json: ["delay": delay], bearer: s.accessToken
            )
        } catch let error as HTTPError where error.status == 404 && error.message == "Unknown device" {
            throw HTTPError(status: 404, message:
                "this device isn't registered with Home Assistant. Reopen the app to register it, then try again")
        } catch let error as HTTPError where error.status == 404 || error.status == 405 {
            throw HTTPError(status: error.status, message:
                "update the Callback integration in Home Assistant (1.1.0 or newer), then try again")
        }
    }

    func decline(callID: String, reason: String) async {
        guard let s = try? await session() else { return }
        var comps = URLComponents(
            url: s.baseURL.appending(path: "api/callback/calls/\(callID)/decline"),
            resolvingAgainstBaseURL: false
        )!
        comps.queryItems = [URLQueryItem(name: "reason", value: reason)]
        _ = try? await HTTP.send(comps.url!, bearer: s.accessToken)
    }

    func callSocketRequest(callID: String) async throws -> URLRequest {
        let s = try await session()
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
        let s = try await session()
        if let url = URL(string: path), url.scheme != nil { return (url, s.accessToken) }
        return (URL(string: path, relativeTo: s.baseURL)!.absoluteURL, s.accessToken)
    }

    func hasCall(_ callID: String) async -> Bool {
        // A plain GET of the call's socket: Home Assistant answers 404 for a
        // call it doesn't have, and refuses the non-WebSocket request otherwise.
        guard let s = try? await session() else { return false }
        var request = URLRequest(
            url: s.baseURL.appending(path: "api/callback/calls/\(callID)/ws"), timeoutInterval: 5
        )
        request.setValue("Bearer \(s.accessToken)", forHTTPHeaderField: "Authorization")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return status != 404 && status != 401 && status != 403
    }
}

/// The client for an incoming call, which finds its home first: the one
/// whose Home Assistant id the push names, the only home, or (for a push
/// from an older relay without `home_id`) the home that has the call.
final class IncomingCallClient: HomeAssistantClient, @unchecked Sendable {
    private let found: Task<HomeAssistantClient?, Never>

    init(homeID: String?, callID: String, clients: HomeClients, sessions: SessionStore, log: DebugLogging) {
        found = Task {
            let homes = await sessions.homes
            if let homeID, let home = homes.first(where: { $0.homeID == homeID }) {
                return clients.client(for: home.id)
            }
            if homes.count == 1, let home = homes.first {
                return clients.client(for: home.id)
            }
            log.log("callkit", "push for \(homeID == nil ? "an unnamed home" : "an unknown home"); " +
                "asking \(homes.count) homes which one is calling")
            return await withTaskGroup(of: HomeAssistantClient?.self) { group in
                for home in homes {
                    let client = clients.client(for: home.id)
                    group.addTask { await client.hasCall(callID) ? client : nil }
                }
                for await client in group where client != nil {
                    group.cancelAll()
                    return client
                }
                return nil
            }
        }
    }

    private func resolved() async throws -> HomeAssistantClient {
        guard let client = await found.value else {
            throw HTTPError(status: 404, message: "None of the homes on this device placed this call")
        }
        return client
    }

    func register(voipToken: String?) async throws -> DeviceRegistration {
        try await resolved().register(voipToken: voipToken)
    }
    func update(name: String?, entityID: String?) async throws -> DeviceUpdate {
        try await resolved().update(name: name, entityID: entityID)
    }
    func unregister() async {
        if let client = try? await resolved() { await client.unregister() }
    }
    func startCall() async throws -> String { try await resolved().startCall() }
    func scheduleTestCall(delay: Int) async throws { try await resolved().scheduleTestCall(delay: delay) }
    func decline(callID: String, reason: String) async {
        if let client = try? await resolved() { await client.decline(callID: callID, reason: reason) }
    }
    func callSocketRequest(callID: String) async throws -> URLRequest {
        try await resolved().callSocketRequest(callID: callID)
    }
    func resolve(_ path: String) async throws -> (URL, String) { try await resolved().resolve(path) }
    func hasCall(_ callID: String) async -> Bool {
        guard let client = try? await resolved() else { return false }
        return await client.hasCall(callID)
    }
}

/// Settings the user can change about this device.
protocol DeviceSettings: AnyObject, Sendable {
    /// This device's name for homes added from now on (each home keeps its own).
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
