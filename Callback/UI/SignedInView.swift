import SwiftDependencyInjection
import SwiftUI

/// Signed in: the Home, Calls and Settings tabs, with the call screen
/// over them while a call is on (on the Mac it's a window of its own).
struct SignedInView: View {
    private let resolver: DependencyContainer
    #if !os(macOS)
    @ObservedObject private var calls: CallManager
    #endif

    init(_ resolver: DependencyContainer) {
        self.resolver = resolver
        #if !os(macOS)
        calls = resolver.resolveRequired()
        #endif
    }

    var body: some View {
        TabView {
            NavigationStack {
                HomeView(resolver)
            }
            .tabItem { Label("Home", systemImage: "house.fill") }

            NavigationStack {
                CallsView(resolver)
            }
            .tabItem { Label("Calls", systemImage: "clock.fill") }

            NavigationStack {
                SettingsView(resolver)
            }
            .tabItem { Label("Settings", systemImage: "gearshape.fill") }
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
