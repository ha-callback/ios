import Foundation
import SwiftDependencyInjection

/// How a home's registration went, for the Settings tab.
struct HomeStatus: Equatable {
    var text = "Not registered"
    /// The last registration failed, or registered without push because the
    /// relay didn't answer. Shows "Retry" and registers again when the
    /// network comes back.
    var failed = false
    /// The push relay Home Assistant asked for at the last registration.
    var relayHost: String?
    /// The last registration reached Home Assistant, so `relayHost` is known.
    var registered = false

    /// What a home's page shows as the push relay, once registered.
    var relayText: String? {
        guard registered else { return nil }
        return relayHost ?? "None: Home Assistant sends calls itself"
    }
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
    /// Refused once: "Allow microphone" can't ask again, so Settings shows
    /// a button that opens the system's Settings app instead.
    @Published private(set) var microphoneRefused: Bool
    /// Only ever false on the Mac (see NotificationPermission).
    @Published private(set) var notificationsAllowed = true

    private static let selectedHomeKey = "selected_home_id"

    private let sessions: SessionStore
    private let login: LoginService
    private let clients: HomeClients
    private let relay: RelayService
    private let push: PushTokenProvider
    private let settings: DeviceSettings
    private let microphone: MicrophonePermission
    private let notifications: NotificationPermission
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
        notifications: NotificationPermission,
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
        self.notifications = notifications
        self.history = history
        self.network = network
        self.log = log
        microphoneAllowed = microphone.isGranted
        microphoneRefused = microphone.wasRefused
        Task { await refreshPermissions() }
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
            notifications: resolver.resolveRequired(),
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
            status.registered = true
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

    /// How long Home Assistant waits before ringing with a test call, so
    /// there's time to lock the device first.
    static let testCallDelay = 30

    /// Ask a home to ring this device in `testCallDelay` seconds. Returns an
    /// error message, or nil.
    func scheduleTestCall(_ homeID: String) async -> String? {
        do {
            try await clients.client(for: homeID).scheduleTestCall(delay: Self.testCallDelay)
            log.log("app", "test call scheduled in \(Self.testCallDelay) s")
            return nil
        } catch let error as HTTPError {
            return error.message
        } catch {
            return error.localizedDescription
        }
    }

    func requestMicrophone() async {
        microphoneAllowed = await microphone.request()
        microphoneRefused = microphone.wasRefused
    }

    /// A permission the app needs is missing: the Settings tab shows a badge
    /// and a way to fix it.
    var needsPermissions: Bool { !microphoneAllowed || !notificationsAllowed }

    /// Reads the permissions again, for when they may have been changed in
    /// the system's settings (the app coming back to the front).
    func refreshPermissions() async {
        microphoneAllowed = microphone.isGranted
        microphoneRefused = microphone.wasRefused
        notificationsAllowed = await notifications.isAllowed()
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
