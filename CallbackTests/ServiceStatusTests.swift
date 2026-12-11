import Testing
@testable import Callback

/// The relay outage flag from Remote Config.
@MainActor
struct ServiceStatusTests {
    @Test func outageStartingShowsTheAlert() {
        let status = ServiceStatus()
        status.setRelayOutage(true)
        #expect(status.relayOutage)
        #expect(status.showOutageAlert)
    }

    @Test func dismissedAlertStaysDismissedWhileTheOutageLasts() {
        let status = ServiceStatus()
        status.setRelayOutage(true)
        status.showOutageAlert = false
        status.setRelayOutage(true)  // fetched again, unchanged
        #expect(!status.showOutageAlert)
    }

    @Test func outageEndingClearsEverything() {
        let status = ServiceStatus()
        status.setRelayOutage(true)
        status.setRelayOutage(false)
        #expect(!status.relayOutage)
        #expect(!status.showOutageAlert)
    }

    @Test func noOutageNoAlert() {
        let status = ServiceStatus()
        status.setRelayOutage(false)
        #expect(!status.showOutageAlert)
    }
}
