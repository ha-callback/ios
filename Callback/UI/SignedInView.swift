import SwiftDependencyInjection
import SwiftUI

/// Signed in: the Call, Calls and Settings tabs, with the call screen
/// over them while a call is on (on the Mac it's a window of its own).
struct SignedInView: View {
    private let resolver: DependencyContainer
    @ObservedObject private var state: AppState
    @ObservedObject private var status: ServiceStatus
    #if !os(macOS)
    @ObservedObject private var calls: CallManager
    #endif

    init(_ resolver: DependencyContainer) {
        self.resolver = resolver
        state = resolver.resolveRequired()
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
                SettingsView(resolver)
            }
            .tabItem { Label("Settings", image: "mdi.cog") }
            // The relay is down, or a permission the app needs is missing.
            .badge(status.relayOutage || state.needsPermissions ? Text("!") : nil)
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

#Preview("Microphone not allowed") {
    SignedInView(.forPreview(microphoneAllowed: false))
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
