import Combine
import Foundation

/// "Full logging": normally the debug log says how long each line said on a
/// call is, not what was said, because people share the log. Turned on, it
/// logs the words too, for `duration`, then turns itself off. The end time is
/// kept in `defaults`, so it survives the app being closed.
final class FullLogging: ObservableObject, @unchecked Sendable {
    static let shared = FullLogging()
    static let duration: TimeInterval = 30 * 60

    private let defaults: UserDefaults
    private let now: () -> Date
    private let key = "fullLoggingUntil"

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
    }

    /// When full logging turns off; nil when it's off.
    var until: Date? {
        let seconds = defaults.double(forKey: key)
        guard seconds > 0 else { return nil }
        let end = Date(timeIntervalSince1970: seconds)
        return end > now() ? end : nil
    }

    var isOn: Bool { until != nil }

    func turnOn() {
        objectWillChange.send()
        defaults.set(now().addingTimeInterval(Self.duration).timeIntervalSince1970, forKey: key)
    }

    func turnOff() {
        objectWillChange.send()
        defaults.removeObject(forKey: key)
    }

    /// What was said, or only its length while full logging is off.
    func said(_ text: String) -> String {
        isOn ? text : "\(text.count) characters"
    }
}
