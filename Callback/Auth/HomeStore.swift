import Foundation

/// What we keep after signing in. Both sign-in methods (password and QR)
/// end with a normal Home Assistant refresh token for `clientID`.
struct HASession: Codable, Equatable {
    var baseURL: URL
    var clientID: String
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
}

/// A Home Assistant this device is signed in to, and how it appears there.
struct Home: Codable, Identifiable, Equatable {
    /// Local id (not Home Assistant's).
    var id: String
    var session: HASession
    /// Home Assistant's instance id (from the integration), which pushes
    /// carry as `home_id`; nil until the first registration.
    var homeID: String?
    /// The home's name, as Home Assistant reports it.
    var name: String?
    /// This device's name in that Home Assistant.
    var deviceName: String
    /// This device's assist satellite entity there, once added.
    var entityID: String?
    /// The Home Assistant user this device is signed in as.
    var userName: String?

    /// What to call this home in the app.
    var title: String { name ?? session.baseURL.host() ?? "Home Assistant" }
}

enum AuthError: LocalizedError {
    case signedOut
    var errorDescription: String? { "Not signed in to this Home Assistant" }
}

/// The homes this device is signed in to; hands out valid access tokens.
protocol SessionStore: Sendable {
    var homes: [Home] { get async }
    /// Add a signed-in home, or give a new session to the home at the same
    /// address. Returns the home.
    @discardableResult
    func add(_ session: HASession, deviceName: String) async -> Home
    /// Save a home's details (name, entity id...).
    func update(_ home: Home) async
    func remove(_ id: String) async
    /// The home's session, refreshed if its access token is about to expire.
    func validSession(for id: String) async throws -> HASession
}

/// Owns the homes (in the keychain) and refreshes each one's access token,
/// one refresh at a time per home.
actor HomeStore: SessionStore {
    private static let key = "homes"
    /// Before several homes: one session under this key.
    private static let legacyKey = "session"

    private let login: LoginService
    private var list: [Home] = []
    private var refreshTasks: [String: Task<HASession, Error>] = [:]

    init(login: LoginService, legacyDeviceName: String) {
        self.login = login
        if let data = Keychain.load(Self.key), let saved = try? JSONDecoder().decode([Home].self, from: data) {
            list = saved
        } else if let data = Keychain.load(Self.legacyKey),
                  let session = try? JSONDecoder().decode(HASession.self, from: data) {
            // Signed in before homes existed: that's the first home.
            list = [Home(id: UUID().uuidString, session: session, deviceName: legacyDeviceName)]
            if let data = try? JSONEncoder().encode(list) { Keychain.save(data, for: Self.key) }
            Keychain.delete(Self.legacyKey)
        }
    }

    var homes: [Home] { list }

    @discardableResult
    func add(_ session: HASession, deviceName: String) -> Home {
        if let index = list.firstIndex(where: { $0.session.baseURL == session.baseURL }) {
            list[index].session = session
            refreshTasks[list[index].id] = nil
            save()
            return list[index]
        }
        let home = Home(id: UUID().uuidString, session: session, deviceName: deviceName)
        list.append(home)
        save()
        return home
    }

    func update(_ home: Home) {
        guard let index = list.firstIndex(where: { $0.id == home.id }) else { return }
        list[index] = home
        save()
    }

    func remove(_ id: String) {
        list.removeAll { $0.id == id }
        refreshTasks[id] = nil
        save()
    }

    func validSession(for id: String) async throws -> HASession {
        guard let home = list.first(where: { $0.id == id }) else { throw AuthError.signedOut }
        let session = home.session
        if session.expiresAt.timeIntervalSinceNow > 60 { return session }
        if let task = refreshTasks[id] { return try await task.value }

        let task = Task { [login] in try await login.refresh(session) }
        refreshTasks[id] = task
        defer { refreshTasks[id] = nil }
        do {
            let refreshed = try await task.value
            if let index = list.firstIndex(where: { $0.id == id }) {
                list[index].session = refreshed
                save()
            }
            return refreshed
        } catch let error as HTTPError where error.status == 400 || error.status == 403 {
            // The refresh token was revoked (e.g. the phone was deleted in HA).
            remove(id)
            throw AuthError.signedOut
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(list) {
            Keychain.save(data, for: Self.key)
        }
    }
}
