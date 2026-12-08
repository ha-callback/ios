import Foundation
import SwiftDependencyInjection

@MainActor
final class AppState: ObservableObject {
    @Published private(set) var session: HASession?
    @Published private(set) var registration: String = "Not registered"
    /// The last registration failed, or registered without push because the
    /// relay didn't answer. Shows "Retry" and registers again when the
    /// network comes back.
    @Published private(set) var registrationFailed = false
    /// This phone's satellite entity in Home Assistant, e.g.
    /// "assist_satellite.iphone_15_pro"; nil until registered.
    @Published private(set) var entityID: String?
    @Published var deviceName: String {
        didSet { settings.deviceName = deviceName }
    }
    @Published private(set) var microphoneAllowed: Bool
    /// A pairing request is running (QR code, pasted link or Camera app).
    @Published private(set) var pairing = false
    /// Why the last pairing attempt failed, for an alert.
    @Published var pairingError: String?

    private let sessions: SessionStore
    private let login: LoginService
    private let client: HomeAssistantClient
    private let relay: RelayService
    private let push: PushTokenProvider
    private let settings: DeviceSettings
    private let microphone: MicrophonePermission
    private let history: CallHistory
    private let network: NetworkMonitor
    let log: DebugLogging
    /// The push relay Home Assistant asked for at the last registration.
    private var relayHost: String?

    init(
        sessions: SessionStore,
        login: LoginService,
        client: HomeAssistantClient,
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
        self.client = client
        self.relay = relay
        self.push = push
        self.settings = settings
        self.microphone = microphone
        self.history = history
        self.network = network
        self.log = log
        deviceName = settings.deviceName
        microphoneAllowed = microphone.isGranted
        Task { session = await sessions.current; await register() }
        push.onTokenChange = { [weak self] _ in
            Task { await self?.register() }
        }
        network.onReconnect = { [weak self] in
            guard let self, registrationFailed, session != nil else { return }
            log.log("app", "network is back; registering again")
            Task { await self.register() }
        }
    }

    convenience init(_ resolver: DependencyContainer) {
        self.init(
            sessions: resolver.resolveRequired(),
            login: resolver.resolveRequired(),
            client: resolver.resolveRequired(),
            relay: resolver.resolveRequired(),
            push: resolver.resolveRequired(),
            settings: resolver.resolveRequired(),
            microphone: resolver.resolveRequired(),
            history: resolver.resolveRequired(),
            network: resolver.resolveRequired(),
            log: resolver.resolveRequired()
        )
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
        await sessions.set(new)
        session = new
        await requestMicrophone()
        await register()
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

    func register() async {
        guard await sessions.current != nil else {
            session = nil
            return
        }
        let token = push.token
        do {
            let result = try await client.register(voipToken: token)
            relayHost = result.relayURL?.host()
            entityID = result.entityID
            registrationFailed = result.relayError != nil
            if token == nil {
                registration = "Registered, waiting for push token"
            } else if let relayError = result.relayError {
                registration = "Registered, but calls can't reach this phone yet: the push relay " +
                    "(\(relayHost ?? "unknown")) didn't answer. \(relayError)"
            } else {
                registration = "Ready to receive calls"
            }
        } catch AuthError.signedOut {
            session = nil
        } catch let error as HTTPError where error.status == 404 {
            registrationFailed = true
            registration = "Install the Callback integration in Home Assistant"
        } catch {
            registrationFailed = true
            registration = "Registration failed: \(error.localizedDescription)"
        }
        log.log("app", "registration: \(registration)")
    }

    func requestMicrophone() async {
        microphoneAllowed = await microphone.request()
    }

    func signOut() async {
        await client.unregister()
        let current = await sessions.current
        if let current { await login.revoke(current) }
        await sessions.set(nil)
        relay.clearCache()
        // The calls belong to the account that's leaving.
        history.clear()
        session = nil
        registration = "Not registered"
        registrationFailed = false
        entityID = nil
    }

    /// Context for whoever reads a shared debug log (no secrets).
    var debugLogHeader: [String: String] {
        [
            "Device": DeviceInfo.deviceDescription,
            "Server": session?.baseURL.host() ?? "not signed in",
            "Registration": registration,
            "Push token": push.token == nil ? "none" : "received",
            "APNs environment": APSEnvironment.isSandbox ? "sandbox" : "production",
            "Relay": relayHost ?? "none (direct push)",
        ]
    }
}
