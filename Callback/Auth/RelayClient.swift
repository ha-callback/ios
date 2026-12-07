import Foundation

/// The push relay that holds the APNs key for the App Store build. Home
/// Assistant says which relay to use, and only when one is needed.
protocol RelayService: Sendable {
    /// Relay token for this device's push token. `platform`: "ios" (VoIP
    /// token; iPhone, iPad, Vision Pro) or "macos" (regular device token).
    func registration(relayURL: URL, pushToken: String, sandbox: Bool, platform: String) async throws -> RelayRegistration
    /// Drop cached tokens, e.g. after the relay's secret was rotated.
    func clearCache()
}

struct RelayRegistration: Codable, Equatable {
    let relayToken: String
    let pushURL: String
}

struct RelayClient: RelayService {
    /// Cached: the relay is stateless, so the same inputs keep working until
    /// the relay's secret is rotated.
    func registration(relayURL url: URL, pushToken: String, sandbox: Bool, platform: String) async throws -> RelayRegistration {
        let cacheKey = "relay:\(url.absoluteString)|\(platform)|\(pushToken)|\(sandbox)"
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           let cached = try? JSONDecoder().decode(RelayRegistration.self, from: data) {
            return cached
        }
        let result = try await HTTP.send(
            url.appending(path: "v1/register"),
            json: platform == "macos"
                ? ["platform": "macos", "device_token": pushToken, "sandbox": sandbox]
                : ["voip_token": pushToken, "sandbox": sandbox]
        ) as? [String: Any]
        guard let token = result?["relay_token"] as? String,
              let pushURL = result?["push_url"] as? String
        else { throw HTTPError(status: 0, message: "Unexpected relay response") }
        let reg = RelayRegistration(relayToken: token, pushURL: pushURL)
        UserDefaults.standard.set(try? JSONEncoder().encode(reg), forKey: cacheKey)
        return reg
    }

    func clearCache() {
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("relay:") {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
