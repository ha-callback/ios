import AuthenticationServices
import Foundation
import SwiftDependencyInjection

/// The signed-out screen: pair with a QR code (or pasted link), or log in on
/// Home Assistant's own login page after asking for its address.
@MainActor
final class LoginViewModel: ObservableObject {
    /// The Home Assistant address typed into the prompt. Kept after a failed
    /// attempt, so the next try starts from it.
    @Published var serverText = ""
    /// The "Log in with Home Assistant" address prompt is showing.
    @Published var askingForServer = false
    /// The QR code scanner is showing.
    @Published var scanning = false
    /// Checking the server or showing its login page.
    @Published private(set) var signingIn = false
    /// Why logging in failed, for an alert.
    @Published var signInError: String?
    /// Home Assistant only answered over http: confirm before logging in.
    @Published var insecureServer: URL?

    typealias Authenticate = (OAuthRequest) async throws -> URL
    /// Kept while the http warning is showing.
    private var pendingAuthenticate: Authenticate?

    static let serverExample = "homeassistant.local:8123"

    private let state: AppState

    init(state: AppState) {
        self.state = state
    }

    convenience init(_ resolver: DependencyContainer) {
        self.init(state: resolver.resolveRequired())
    }

    func logInWithHomeAssistant() {
        askingForServer = true
    }

    func scanQRCode() {
        scanning = true
    }

    /// A QR code scanned in the app, or a pairing link pasted into it.
    func pair(link: String) async {
        scanning = false
        await state.pair(link: link.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Log in at the address in `serverText`. Without a scheme, https is
    /// tried first, then http; http asks first (`insecureServer`).
    /// `authenticate` shows Home Assistant's login page and returns where it
    /// redirected to.
    func signIn(authenticate: @escaping Authenticate) async {
        guard !signingIn else { return }
        let candidates = LoginAPI.candidates(serverText)
        guard !candidates.isEmpty else {
            signInError = "Enter your Home Assistant's address, for example \(Self.serverExample)."
            return
        }
        signingIn = true
        let url: URL
        do {
            url = try await state.findServer(candidates)
        } catch {
            signingIn = false
            signInError = message(for: error, candidates: candidates)
            return
        }
        if url.scheme == "http" {
            signingIn = false
            pendingAuthenticate = authenticate
            insecureServer = url
            return
        }
        await logIn(at: url, authenticate: authenticate)
    }

    /// The person chose to log in over http anyway.
    func continueInsecure(at url: URL) async {
        guard let authenticate = pendingAuthenticate else { return }
        insecureServer = nil
        pendingAuthenticate = nil
        signingIn = true
        await logIn(at: url, authenticate: authenticate)
    }

    func cancelInsecure() {
        insecureServer = nil
        pendingAuthenticate = nil
    }

    /// The warning before logging in over http.
    static func insecureWarning(for url: URL) -> String {
        "\(url.host() ?? "Home Assistant") only answers over http, which isn't encrypted. People on the same " +
            "network could see your login and what's said on calls. Use https if you can, for example " +
            "Home Assistant Cloud or a reverse proxy."
    }

    private func logIn(at url: URL, authenticate: Authenticate) async {
        signingIn = true
        defer { signingIn = false }
        do {
            try await state.signIn(baseURL: url, authenticate: authenticate)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return  // the user closed the login page
        } catch {
            signInError = message(for: error, candidates: [url])
        }
    }

    private func message(for error: Error, candidates: [URL]) -> String {
        let host = candidates.first?.host() ?? serverText
        guard let error = error as? URLError else { return error.localizedDescription }
        if error.code == .appTransportSecurityRequiresSecureConnection {
            // Apple only allows http to local addresses.
            return "\(host) doesn't answer over https, and Callback can only use http on your local " +
                "network. Set up https for Home Assistant (for example Home Assistant Cloud or a " +
                "reverse proxy), or use its local address at home."
        }
        return "Couldn't reach Home Assistant at \(host). If that's a local address, connect this device to " +
            "the same network (and allow Local Network access for Callback in Settings); away from home, " +
            "use your remote URL."
    }
}
