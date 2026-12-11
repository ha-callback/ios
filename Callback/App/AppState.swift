import Foundation
import SwiftDependencyInjection

/// How a home's registration went, for Homes.
struct HomeStatus: Equatable {
    var text = "Not registered"
    /// The last registration failed, or registered without push because the
    /// relay didn't answer. Shows "Retry" and registers again when the
    /// network comes back.
    var failed = false
    /// The push relay Home Assistant asked for at the last registration.
    var relayHost: String?
}

@MainActor
final class AppState: ObservableObject {
    /// The homes this device is signed in to, in the order they were added.
    @Published private(set) var homes: [Home] = []
    @Published private(set) var statuses: [String: HomeStatus] = [:]
    /// The home the Call tab calls; remembered.
    @Published var selectedHomeID: String? {
        didSet { UserDefaults.standard.set(selectedHomeID, forKey: Self.selectedHomeKey) }
    }
    @Published private(set) var microphoneAllowed: Bool
    /// A pairing request is running (QR code, pasted link or Camera app).
    @Published private(set) var pairing = false
    /// Why the last pairing attempt failed, for an alert.
    @Published var pairingError: String?

    private static let selectedHomeKey = "selected_home_id"

    private let sessions: SessionStore
    private let login: LoginService
    private let clients: HomeClients
    private let relay: RelayService
    private let push: PushTokenProvider
    private let settings: DeviceSettings
    private let microphone: MicrophonePermission
    private let history: CallHistory
    private let network: NetworkMonitor
    let log: DebugLogging

    init(
        sessions: SessionStore,
        login: LoginService,
        clients: HomeClients,
        relay: RelayService,
        push: PushTokenProvider,
        settings: DeviceSettings,
        microphone: MicrophonePermission,
        history: CallHistory,
        network: NetworkMonitor,
        log: DebugLogging
    ) {
        self.sessions = sessions
        self.login = login
        self.clients = clients
        self.relay = relay
        self.push = push
        self.settings = settings
        self.microphone = microphone
        self.history = history
        self.network = network
        self.log = log
        microphoneAllowed = microphone.isGranted
        selectedHomeID = UserDefaults.standard.string(forKey: Self.selectedHomeKey)
        Task { await reloadHomes(); await register() }
        push.onTokenChange = { [weak self] _ in
            Task { await self?.register() }
        }
        network.onReconnect = { [weak self] in
            guard let self, statuses.values.contains(where: \.failed) else { return }
            log.log("app", "network is back; registering again")
            Task { await self.register() }
        }
    }

    convenience init(_ resolver: DependencyContainer) {
        self.init(
            sessions: resolver.resolveRequired(),
            login: resolver.resolveRequired(),
            clients: resolver.resolveRequired(),
            relay: resolver.resolveRequired(),
            push: resolver.resolveRequired(),
            settings: resolver.resolveRequired(),
            microphone: resolver.resolveRequired(),
            history: resolver.resolveRequired(),
            network: resolver.resolveRequired(),
            log: resolver.resolveRequired()
        )
    }

    /// Signed in to at least one home.
    var isSignedIn: Bool { !homes.isEmpty }

    /// The home the Call tab calls: the one picked, else the first.
    var selectedHome: Home? {
        homes.first { $0.id == selectedHomeID } ?? homes.first
    }

    func status(of home: Home) -> HomeStatus {
        statuses[home.id] ?? HomeStatus()
    }

    private func reloadHomes() async {
        homes = await sessions.homes
        statuses = statuses.filter { id, _ in homes.contains { $0.id == id } }
    }

    /// Sign in on Home Assistant's own login page (see OAuthRequest).
    /// `authenticate` shows the system sign-in sheet and returns its callback.
    /// The first of `candidates` that answers as a Home Assistant with
    /// Callback. Moves on only when a server can't be reached; any answer
    /// (such as "Callback isn't installed") is the result.
    func findServer(_ candidates: [URL]) async throws -> URL {
        var lastError: Error = URLError(.badURL)
        for url in candidates {
            do {
                try await login.checkServer(baseURL: url)
                log.log("app", "found Home Assistant at \(url.scheme ?? "?")://\(url.host() ?? "?")")
                return url
            } catch let error as URLError {
                log.log("app", "no answer from \(url.scheme ?? "?")://\(url.host() ?? "?"): \(error.code.rawValue)")
                lastError = error
            }
        }
        throw lastError
    }

    func signIn(baseURL url: URL, authenticate: (OAuthRequest) async throws -> URL) async throws {
        try await login.checkServer(baseURL: url)
        let request = OAuthRequest(baseURL: url)
        let callback = try await authenticate(request)
        await signedIn(try await request.complete(with: callback, login: login))
    }

    func signedIn(_ new: HASession) async {
        let home = await sessions.add(new, deviceName: settings.deviceName)
        await reloadHomes()
        // The first home is the one to call; later ones keep the choice.
        if !homes.contains(where: { $0.id == selectedHomeID }) { selectedHomeID = home.id }
        await requestMicrophone()
        await register(home.id)
    }

    nonisolated static let notAPairingCode =
        "That isn't a Callback pairing code. In Home Assistant, open the Callback device, " +
        "press \"New pairing code\", then scan the QR code that appears."

    /// Pair from hacallback://pair?url=...&code=... (QR code, pasted link or
    /// deep link). Progress and errors are published for the UI.
    func pair(link: String) async {
        guard !pairing else { return }
        guard let comps = URLComponents(string: link), comps.scheme == "hacallback", comps.host == "pair",
              let urlText = comps.queryItems?.first(where: { $0.name == "url" })?.value,
              let code = comps.queryItems?.first(where: { $0.name == "code" })?.value,
              let url = LoginAPI.normalize(urlText)
        else {
            pairingError = Self.notAPairingCode
            return
        }
        pairing = true
        defer { pairing = false }
        do {
            await signedIn(try await login.pair(baseURL: url, code: code))
        } catch {
            pairingError = Self.describePairingError(error, host: url.host() ?? urlText)
        }
    }

    private static func describePairingError(_ error: Error, host: String) -> String {
        if let error = error as? HTTPError {
            switch error.status {
            case 401:
                return "This pairing code has expired or was already used. Press \"New pairing code\" " +
                    "in Home Assistant and scan the new QR code."
            case 404:
                return "\(host) doesn't have the Callback integration installed, or it's out of date."
            case 400:
                return "Home Assistant rejected the pairing request: \(error.message)"
            default:
                return "Home Assistant returned an error: \(error.localizedDescription)"
            }
        }
        if (error as? URLError) != nil {
            return "Couldn't reach Home Assistant at \(host). If that's a local address, connect " +
                "this phone to the same network (and allow Local Network access for Callback in " +
                "Settings); away from home, Home Assistant needs a remote URL."
        }
        return error.localizedDescription
    }

    /// Register with every home.
    func register() async {
        await reloadHomes()
        for home in homes { await register(home.id) }
    }

    /// Register with one home: keeps the push token, device name and app
    /// version up to date there, and learns the home's name and id.
    func register(_ homeID: String) async {
        guard var home = await sessions.homes.first(where: { $0.id == homeID }) else { return }
        let token = push.token
        var status = HomeStatus()
        do {
            let result = try await clients.client(for: homeID).register(voipToken: token)
            status.relayHost = result.relayURL?.host()
            status.failed = result.relayError != nil
            home.entityID = result.entityID
            home.homeID = result.homeID ?? home.homeID
            home.name = result.homeName ?? home.name
            home.userName = result.userName ?? home.userName
            await sessions.update(home)
            if token == nil {
                status.text = "Registered, waiting for push token"
            } else if let relayError = result.relayError {
                status.text = "Registered, but calls can't reach this device yet: the push relay " +
                    "(\(status.relayHost ?? "unknown")) didn't answer. \(relayError)"
            } else {
                status.text = "Ready to receive calls"
            }
            await removeDuplicates(of: home)
        } catch AuthError.signedOut {
            status.text = "Signed out"
        } catch let error as HTTPError where error.status == 404 {
            status.failed = true
            status.text = "Install the Callback integration in Home Assistant"
        } catch {
            status.failed = true
            status.text = "Registration failed: \(error.localizedDescription)"
        }
        statuses[homeID] = status
        await reloadHomes()
        log.log("app", "registration with \(home.session.baseURL.host() ?? "?"): \(status.text)")
    }

    /// The same Home Assistant added twice (e.g. its local and remote
    /// address): keep the newest sign-in.
    private func removeDuplicates(of home: Home) async {
        guard let homeID = home.homeID else { return }
        for other in await sessions.homes where other.id != home.id && other.homeID == homeID {
            log.log("app", "\(other.session.baseURL.host() ?? "?") is the same home; removing it")
            await sessions.remove(other.id)
            if selectedHomeID == other.id { selectedHomeID = home.id }
        }
    }

    /// Rename this device in a home. Returns an error message, or nil.
    func rename(_ homeID: String, to name: String) async -> String? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, var home = homes.first(where: { $0.id == homeID }) else { return nil }
        home.deviceName = name
        await sessions.update(home)
        await reloadHomes()
        do {
            _ = try await clients.client(for: homeID).update(name: name, entityID: nil)
        } catch {
            // Saved here; the next registration sends it.
            log.log("app", "rename failed: \(error.localizedDescription)")
        }
        return nil
    }

    /// Change this device's entity id in a home. Returns an error message, or nil.
    func setEntityID(_ homeID: String, to entityID: String) async -> String? {
        let entityID = entityID.trimmingCharacters(in: .whitespaces).lowercased()
        guard var home = homes.first(where: { $0.id == homeID }), entityID != home.entityID else { return nil }
        guard entityID.hasPrefix("assist_satellite."), entityID.count > "assist_satellite.".count else {
            return "The entity ID must start with assist_satellite., e.g. assist_satellite.kitchen_ipad"
        }
        do {
            let result = try await clients.client(for: homeID).update(name: nil, entityID: entityID)
            home.entityID = result.entityID
            await sessions.update(home)
            await reloadHomes()
            return nil
        } catch let error as HTTPError {
            return error.message
        } catch {
            return error.localizedDescription
        }
    }

    func requestMicrophone() async {
        microphoneAllowed = await microphone.request()
    }

    /// Sign out of one home: it can no longer call this device.
    func remove(_ homeID: String) async {
        guard let home = homes.first(where: { $0.id == homeID }) else { return }
        await clients.client(for: homeID).unregister()
        await login.revoke(home.session)
        await sessions.remove(homeID)
        statuses[homeID] = nil
        await reloadHomes()
        if selectedHomeID == homeID { selectedHomeID = homes.first?.id }
        if homes.isEmpty {
            relay.clearCache()
            // The calls belong to the accounts that left.
            history.clear()
        }
    }

    /// Context for whoever reads a shared debug log (no secrets).
    var debugLogHeader: [String: String] {
        var header = [
            "Device": DeviceInfo.deviceDescription,
            "Push token": push.token == nil ? "none" : "received",
            "APNs environment": APSEnvironment.isSandbox ? "sandbox" : "production",
            "Homes": homes.isEmpty ? "none" : "\(homes.count)",
        ]
        for (index, home) in homes.enumerated() {
            let status = status(of: home)
            header["Home \(index + 1)"] = "\(home.session.baseURL.host() ?? "?"): \(status.text); " +
                "relay \(status.relayHost ?? "none (direct push)")"
        }
        return header
    }
}
