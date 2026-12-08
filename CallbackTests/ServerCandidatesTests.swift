import Foundation
import Testing
@testable import Callback

/// Which addresses a typed Home Assistant address is tried at.
struct ServerCandidatesTests {
    @Test func withoutSchemeTriesHttpsThenHttp() {
        #expect(LoginAPI.candidates("192.168.2.6:8123").map(\.absoluteString) ==
            ["https://192.168.2.6:8123", "http://192.168.2.6:8123"])
    }

    @Test func typedHttpIsTheOnlyCandidate() {
        #expect(LoginAPI.candidates("http://ha.local:8123").map(\.absoluteString) == ["http://ha.local:8123"])
    }

    @Test func typedHttpsIsTheOnlyCandidate() {
        #expect(LoginAPI.candidates("https://ha.example.com").map(\.absoluteString) == ["https://ha.example.com"])
    }

    @Test func surroundingSpaceAndTrailingSlashAreIgnored() {
        #expect(LoginAPI.candidates("  ha.local:8123/ \n").map(\.absoluteString) ==
            ["https://ha.local:8123", "http://ha.local:8123"])
    }

    @Test func emptyTextHasNoCandidates() {
        #expect(LoginAPI.candidates("   ").isEmpty)
    }
}
