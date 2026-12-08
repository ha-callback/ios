import Foundation
import Testing
@testable import Callback

/// The debug log keeps what's said on calls out unless full logging is on.
struct FullLoggingTests {
    /// Full logging with its own defaults and a clock the test moves on.
    private final class Harness {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let defaults = UserDefaults(suiteName: "FullLoggingTests-\(UUID().uuidString)")!
        lazy var logging = FullLogging(defaults: defaults, now: { [unowned self] in now })
    }

    @Test func offAtFirst() {
        #expect(!Harness().logging.isOn)
    }

    @Test func turningOnLastsThirtyMinutes() {
        let h = Harness()
        h.logging.turnOn()
        #expect(h.logging.until == h.now.addingTimeInterval(30 * 60))
    }

    @Test func onUntilTheThirtyMinutesAreUp() {
        let h = Harness()
        h.logging.turnOn()
        h.now += 30 * 60 - 1
        #expect(h.logging.isOn)
    }

    @Test func turnsItselfOffAfterThirtyMinutes() {
        let h = Harness()
        h.logging.turnOn()
        h.now += 30 * 60
        #expect(h.logging.until == nil)
    }

    @Test func canBeTurnedOffEarly() {
        let h = Harness()
        h.logging.turnOn()
        h.logging.turnOff()
        #expect(!h.logging.isOn)
    }

    @Test func keepsWhatWasSaidOutWhileOff() {
        #expect(Harness().logging.said("How are you?") == "12 characters")
    }

    @Test func logsWhatWasSaidWhileOn() {
        let h = Harness()
        h.logging.turnOn()
        #expect(h.logging.said("How are you?") == "How are you?")
    }
}
