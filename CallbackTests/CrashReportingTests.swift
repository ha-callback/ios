import Testing
@testable import Callback

/// Crash reporting only starts with a real Firebase config.
struct CrashReportingTests {
    @Test func placeholderConfigIsOff() {
        #expect(!CrashReporting.isConfigured(appID: CrashReporting.placeholderAppID))
    }

    @Test func missingAppIDIsOff() {
        #expect(!CrashReporting.isConfigured(appID: ""))
    }

    @Test func realAppIDIsOn() {
        #expect(CrashReporting.isConfigured(appID: "1:1031932827338:ios:a60b924f8dd65948114633"))
    }
}
