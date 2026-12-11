import Foundation

/// Problems on our side that users should know about, set remotely (see
/// RemoteFlags). Shown as an alert, a badge on the Home tab and a banner
/// at the top of Home.
@MainActor
final class ServiceStatus: ObservableObject {
    /// Callback's push relay is having an outage: calls may not ring.
    @Published private(set) var relayOutage: Bool
    /// The alert, shown on launch (and when an outage starts while the app
    /// is open) until dismissed.
    @Published var showOutageAlert = false

    static let outageTitle = "Calls may not ring"
    static let outageMessage = "Callback is affected by an outage, so calls from Home Assistant may not ring right now. We're working on it."

    init(relayOutage: Bool = false) {
        self.relayOutage = relayOutage
    }

    func setRelayOutage(_ outage: Bool) {
        if outage, !relayOutage { showOutageAlert = true }
        relayOutage = outage
        if !outage { showOutageAlert = false }
    }
}
