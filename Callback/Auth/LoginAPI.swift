import CryptoKit
import Foundation
import Security

/// Sign-in with Home Assistant's own login page ("Sign in with Home
/// Assistant"), OAuth 2.0 authorization code flow with PKCE (S256):
///
/// - client_id: the server's origin plus "/"
/// - redirect_uri: `<origin>/api/callback/oauth/redirect`, served by the
///   Callback integration on the same host. Home Assistant accepts a
///   redirect URI on the client_id's host without fetching anything, so this
///   works offline and needs no hosted page. The endpoint forwards the result
///   to `hacallback://auth-callback`, which the system sign-in sheet hands back.
struct OAuthRequest {
    let baseURL: URL
    let authorizeURL: URL
    let state: String
    let codeVerifier: String

    static let callbackScheme = "hacallback"

    init(baseURL: URL) {
        self.baseURL = baseURL
        state = Self.randomString()
        codeVerifier = Self.randomString()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(codeVerifier.utf8))))
        var comps = URLComponents(url: baseURL.appending(path: "auth/authorize"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: LoginAPI.clientID(for: baseURL)),
            URLQueryItem(name: "redirect_uri", value: LoginAPI.redirectURI(for: baseURL)),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        authorizeURL = comps.url!
    }

    /// 32 random bytes, base64url: 43 characters, valid as PKCE verifier.
    private static func randomString() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Check the callback (state, error) and exchange the code for tokens.
    func complete(with callback: URL, login: LoginService) async throws -> HASession {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            throw HTTPError(status: 0, message: value("error_description") ?? "Sign-in failed: \(error)")
        }
        guard value("state") == state else {
            throw HTTPError(status: 0, message: "Sign-in response didn't match this request. Please try again.")
        }
        guard let code = value("code") else {
            throw HTTPError(status: 0, message: "Home Assistant didn't return a sign-in code.")
        }
        return try await login.exchange(code: code, verifier: codeVerifier, baseURL: baseURL)
    }
}

/// Home Assistant's sign-in endpoints.
protocol LoginService: Sendable {
    func checkServer(baseURL: URL) async throws
    func exchange(code: String, verifier: String, baseURL: URL) async throws -> HASession
    func refresh(_ s: HASession) async throws -> HASession
    func pair(baseURL: URL, code: String) async throws -> HASession
    func revoke(_ s: HASession) async
}

struct LoginAPI: LoginService {
    static func clientID(for baseURL: URL) -> String {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.path = "/"
        comps.query = nil
        comps.fragment = nil
        return comps.url!.absoluteString
    }

    /// Addresses to try for what was typed: as typed when it has a scheme,
    /// otherwise https first, then http.
    static func candidates(_ text: String) -> [URL] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.contains("://") { return normalize(t).map { [$0] } ?? [] }
        return ["https://", "http://"].compactMap { normalize($0 + t) }
    }

    static func normalize(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains("://") { t = "http://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        guard let url = URL(string: t), url.host != nil else { return nil }
        return url
    }

    static func redirectURI(for baseURL: URL) -> String {
        clientID(for: baseURL) + "api/callback/oauth/redirect"
    }

    func checkServer(baseURL: URL) async throws {
        do {
            _ = try await HTTP.send(baseURL.appending(path: "api/callback/oauth/redirect"), method: "GET")
        } catch let error as HTTPError where error.status == 400 {
            return  // installed: it answers 400 without a code
        } catch let error as HTTPError where error.status == 404 {
            throw HTTPError(status: 404, message:
                "\(baseURL.host() ?? "This server") doesn't have the Callback integration, or it's older " +
                "than 0.3.0. Install or update it from Marketplace.")
        }
    }

    func exchange(code: String, verifier: String, baseURL: URL) async throws -> HASession {
        let client = Self.clientID(for: baseURL)
        let result = try await HTTP.send(
            baseURL.appending(path: "auth/token"),
            form: [
                "grant_type": "authorization_code", "code": code,
                "client_id": client, "code_verifier": verifier,
            ]
        )
        return try Self.session(from: result, baseURL: baseURL, clientID: client, refreshToken: nil)
    }

    func refresh(_ s: HASession) async throws -> HASession {
        let result = try await HTTP.send(
            s.baseURL.appending(path: "auth/token"),
            form: ["grant_type": "refresh_token", "refresh_token": s.refreshToken, "client_id": s.clientID]
        )
        return try Self.session(from: result, baseURL: s.baseURL, clientID: s.clientID, refreshToken: s.refreshToken)
    }

    func pair(baseURL: URL, code: String) async throws -> HASession {
        let client = Self.clientID(for: baseURL)
        let result = try await HTTP.send(
            baseURL.appending(path: "api/callback/pair"),
            json: ["code": code, "client_id": client]
        )
        return try Self.session(from: result, baseURL: baseURL, clientID: client, refreshToken: nil)
    }

    func revoke(_ s: HASession) async {
        _ = try? await HTTP.send(s.baseURL.appending(path: "auth/revoke"), form: ["token": s.refreshToken])
    }

    private static func session(from result: Any?, baseURL: URL, clientID: String, refreshToken: String?) throws -> HASession {
        guard let dict = result as? [String: Any],
              let access = dict["access_token"] as? String,
              let refresh = (dict["refresh_token"] as? String) ?? refreshToken
        else { throw HTTPError(status: 0, message: "Unexpected token response") }
        let expiresIn = (dict["expires_in"] as? NSNumber)?.doubleValue ?? 1800
        return HASession(
            baseURL: baseURL, clientID: clientID, accessToken: access,
            refreshToken: refresh, expiresAt: Date().addingTimeInterval(expiresIn)
        )
    }
}
