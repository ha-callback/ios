import SwiftDependencyInjection
import SwiftUI

/// Signed in: the Call, Calls and Homes tabs, with the call screen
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
                CallView(resolver)
            }
            .tabItem { Label("Call", image: "mdi.phone") }

            NavigationStack {
                CallsView(resolver)
            }
            .tabItem { Label("Calls", image: "mdi.history") }

            NavigationStack {
                HomesView(resolver)
            }
            .tabItem { Label("Homes", image: "mdi.home") }
            .badge(status.relayOutage ? Text("!") : nil)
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
