import AVFoundation
import Foundation

@MainActor
final class AppState: ObservableObject {
    @Published private(set) var session: HASession?
    @Published private(set) var registration: String = "Not registered"
    @Published var deviceName: String = HAClient.deviceName {
        didSet { HAClient.deviceName = deviceName }
    }
    @Published private(set) var microphoneAllowed =
        AVAudioApplication.shared.recordPermission == .granted
    /// A pairing request is running (QR code, pasted link or Camera app).
    @Published private(set) var pairing = false
    /// Why the last pairing attempt failed, for an alert.
    @Published var pairingError: String?

    init() {
        Task { session = await TokenStore.shared.current; await register() }
        PushManager.shared.onTokenChange = { [weak self] _ in
            Task { await self?.register() }
        }
    }

    func signedIn(_ new: HASession) async {
        await TokenStore.shared.set(new)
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
            await signedIn(try await LoginAPI.pair(baseURL: url, code: code))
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
        guard await TokenStore.shared.current != nil else {
            session = nil
            return
        }
        let token = PushManager.shared.token
        do {
            try await HAClient.register(voipToken: token)
            registration = token == nil ? "Registered, waiting for push token" : "Ready to receive calls"
        } catch AuthError.signedOut {
            session = nil
        } catch let error as HTTPError where error.status == 404 {
            registration = "Install the Callback integration in Home Assistant"
        } catch {
            registration = "Registration failed: \(error.localizedDescription)"
        }
        DebugLog.shared.log("app", "registration: \(registration)")
    }

    func requestMicrophone() async {
        microphoneAllowed = await AVAudioApplication.requestRecordPermission()
    }

    func signOut() async {
        await HAClient.unregister()
        let current = await TokenStore.shared.current
        if let current { await LoginAPI.revoke(current) }
        await TokenStore.shared.set(nil)
        RelayClient.clearCache()
        session = nil
        registration = "Not registered"
    }
}
