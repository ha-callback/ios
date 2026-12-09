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

    @Test func anotherAppIDIsOn() {
        #expect(CrashReporting.isConfigured(appID: "1:123456789012:ios:0123456789abcdef"))
    }
}
