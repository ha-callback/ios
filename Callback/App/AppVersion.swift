import Foundation

/// This build's version, as the bottom of the Settings tab shows it.
enum AppVersion {
    /// "Version 1.1.1 (build 42)", from the app's Info.plist values.
    static func text(_ info: [String: Any]?) -> String {
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (build \(build))"
    }
}
