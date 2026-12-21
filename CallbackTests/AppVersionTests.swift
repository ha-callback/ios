import Testing
@testable import Callback

/// The version line at the bottom of the Settings tab.
struct AppVersionTests {
    @Test func showsVersionAndBuild() {
        let info: [String: Any] = ["CFBundleShortVersionString": "1.1.1", "CFBundleVersion": "42"]

        #expect(AppVersion.text(info) == "Version 1.1.1 (build 42)")
    }

    @Test func showsAQuestionMarkForAMissingBuild() {
        #expect(AppVersion.text(["CFBundleShortVersionString": "1.1.1"]) == "Version 1.1.1 (build ?)")
    }

    @Test func showsQuestionMarksWithoutAnInfoPlist() {
        #expect(AppVersion.text(nil) == "Version ? (build ?)")
    }
}
