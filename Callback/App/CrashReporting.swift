import FirebaseCore
import FirebaseCrashlytics
import Foundation

/// Starts Firebase: Crashlytics crash reports, Analytics (active users and
/// crash-free stats; iPhone, iPad and Mac), Performance (app start and
/// network timings; iPhone, iPad and Vision Pro) and Remote Config (see
/// RemoteFlags). These start on their own once Firebase is configured.
/// Needs a real `GoogleService-Info.plist` for this bundle ID; with the
/// placeholder in the repo, and in unit tests, it all stays off.
enum CrashReporting {
    /// The placeholder's app ID (see Callback/GoogleService-Info.plist).
    static let placeholderAppID = "1:000000000000:ios:0000000000000000000000"

    /// A real Firebase app, not the placeholder in the repo.
    static func isConfigured(appID: String) -> Bool {
        !appID.isEmpty && appID != placeholderAppID
    }

    /// Firebase is running in this build (a real config).
    static var isOn: Bool { FirebaseApp.app() != nil }

    static func start(log: DebugLogging) {
        guard NSClassFromString("XCTestCase") == nil else { return }
        guard let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
              let options = FirebaseOptions(contentsOfFile: path),
              isConfigured(appID: options.googleAppID)
        else {
            log.log("crash", "no Firebase config; crash reporting is off")
            return
        }
        FirebaseApp.configure(options: options)
        log.log("crash", "Firebase on: crash reports, analytics, remote config")
    }
}
