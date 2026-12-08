import FirebaseCore
import FirebaseCrashlytics
import Foundation

/// Crash reports through Firebase Crashlytics (no Analytics). Needs a real
/// `GoogleService-Info.plist` for this bundle ID; with the placeholder in the
/// repo, and in unit tests, it stays off.
enum CrashReporting {
    /// The placeholder's app ID (see Callback/GoogleService-Info.plist).
    static let placeholderAppID = "1:000000000000:ios:0000000000000000000000"

    /// A real Firebase app, not the placeholder in the repo.
    static func isConfigured(appID: String) -> Bool {
        !appID.isEmpty && appID != placeholderAppID
    }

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
        log.log("crash", "crash reporting on")
    }
}
