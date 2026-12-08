import AuthenticationServices
import Foundation
import SwiftDependencyInjection
@testable import Callback

/// A Home Assistant whose answer to `checkServer` depends on the scheme, and
/// which remembers every address it was asked about.
actor ScriptedLoginService: LoginService {
    /// The error `checkServer` throws for a scheme ("http" or "https").
    /// A scheme without one answers.
    private let failures: [String: Error]
    private(set) var checked: [URL] = []

    init(failures: [String: Error] = [:]) {
        self.failures = failures
    }

    /// Only answers over http, like a Home Assistant without TLS.
    static func httpOnly() -> ScriptedLoginService {
        ScriptedLoginService(failures: ["https": URLError(.secureConnectionFailed)])
    }

    func checkServer(baseURL: URL) async throws {
        checked.append(baseURL)
        if let error = failures[baseURL.scheme ?? ""] { throw error }
    }

    func exchange(code: String, verifier: String, baseURL: URL) async throws -> HASession { .preview }
    func refresh(_ s: HASession) async throws -> HASession { s }
    func pair(baseURL: URL, code: String) async throws -> HASession { .preview }
    func revoke(_ s: HASession) async {}
}

/// Stands in for the system login sheet: records the requests it was shown
/// and closes as if the person cancelled.
@MainActor
final class LoginSheet {
    private(set) var shown: [OAuthRequest] = []

    func authenticate(_ request: OAuthRequest) async throws -> URL {
        shown.append(request)
        throw ASWebAuthenticationSessionError(.canceledLogin)
    }
}

/// A signed-out AppState with in-memory services and `login` as the server.
@MainActor
func makeState(login: LoginService) -> AppState {
    let resolver = DependencyContainer.forPreview(signedIn: false)
    resolver.register(LoginService.self, registration: .singleton) { login }
    return AppState(resolver)
}

/// A login screen with `text` typed into the address prompt.
@MainActor
func makeLogin(_ text: String, server: LoginService) -> LoginViewModel {
    let model = LoginViewModel(state: makeState(login: server))
    model.serverText = text
    return model
}
