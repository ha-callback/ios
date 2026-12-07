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

    /// Log in at the address in `serverText`. `authenticate` shows Home
    /// Assistant's login page and returns where it redirected to.
    func signIn(authenticate: (OAuthRequest) async throws -> URL) async {
        guard !signingIn else { return }
        guard let url = LoginAPI.normalize(serverText) else {
            signInError = "Enter your Home Assistant's address, for example \(Self.serverExample)."
            return
        }
        signingIn = true
        defer { signingIn = false }
        do {
            try await state.signIn(baseURL: url, authenticate: authenticate)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return  // the user closed the login page
        } catch is URLError {
            signInError = "Couldn't reach Home Assistant at \(url.host() ?? serverText). If that's a local " +
                "address, connect this device to the same network (and allow Local Network access for " +
                "Callback in Settings); away from home, use your remote URL."
        } catch {
            signInError = error.localizedDescription
        }
    }
}
