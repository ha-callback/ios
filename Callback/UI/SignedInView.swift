import SwiftDependencyInjection
import SwiftUI

/// Signed in: the Home, Calls and Settings tabs, with the call screen
/// over them while a call is on (on the Mac it's a window of its own).
struct SignedInView: View {
    private let resolver: DependencyContainer
    @ObservedObject private var status: ServiceStatus
    #if !os(macOS)
    @ObservedObject private var calls: CallManager
    #endif

    init(_ resolver: DependencyContainer) {
        self.resolver = resolver
        status = resolver.resolveRequired()
        #if !os(macOS)
        calls = resolver.resolveRequired()
        #endif
    }

    var body: some View {
        TabView {
            NavigationStack {
                HomeView(resolver)
            }
            .tabItem { Label("Home", image: "mdi.home") }
            .badge(status.relayOutage ? Text("!") : nil)

            NavigationStack {
                CallsView(resolver)
            }
            .tabItem { Label("Calls", image: "mdi.history") }

            NavigationStack {
                SettingsView(resolver)
            }
            .tabItem { Label("Settings", image: "mdi.cog") }
        }
        #if !os(macOS)
        // Closes by itself when the call ends; hanging up is the way out.
        .fullScreenCover(isPresented: .constant(calls.activeCaller != nil)) {
            InCallView(resolver)
        }
        #endif
    }
}

#Preview {
    SignedInView(.forPreview())
}

#Preview("Relay outage") {
    SignedInView(.forPreview(relayOutage: true))
}

#if !os(macOS)
#Preview("On a call") {
    let resolver = DependencyContainer.forPreview()
    resolver.resolveRequired(CallManager.self).showForPreview(
        caller: "Home Assistant",
        transcript: CallManager.Line.previewTranscript,
        connectedAt: Date().addingTimeInterval(-83)
    )
    return SignedInView(resolver)
}
#endif
