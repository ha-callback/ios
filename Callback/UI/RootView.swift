import SwiftDependencyInjection
import SwiftUI

/// Signed out: LoginView. Signed in: SignedInView (tabs).
struct RootView: View {
    private let resolver: DependencyContainer
    @ObservedObject private var state: AppState
    @ObservedObject private var status: ServiceStatus
    #if os(macOS)
    private let calls: CallManager
    @Environment(\.openWindow) private var openWindow
    #endif
    @Environment(\.scenePhase) private var scenePhase

    init(_ resolver: DependencyContainer) {
        self.resolver = resolver
        state = resolver.resolveRequired()
        status = resolver.resolveRequired()
        #if os(macOS)
        calls = resolver.resolveRequired()
        #endif
    }

    var body: some View {
        Group {
            if !state.isSignedIn {
                NavigationStack { LoginView(resolver) }
            } else {
                SignedInView(resolver)
            }
        }
        #if os(macOS)
        .onAppear { calls.openCallWindow = { openWindow(id: CallWindowID.value) } }
        #endif
        .onChange(of: scenePhase) { _, phase in
            // Keep the push token and device name fresh in Home Assistant,
            // and pick up permissions changed in the system's settings.
            if phase == .active {
                Task { await state.register() }
                Task { await state.refreshPermissions() }
            }
        }
        .alert(ServiceStatus.outageTitle, isPresented: $status.showOutageAlert) {
            Button("OK") {}
        } message: { Text(ServiceStatus.outageMessage) }
    }
}

#Preview("Signed out") {
    RootView(.forPreview(signedIn: false))
}

#Preview("Signed in") {
    RootView(.forPreview())
}

#Preview("Relay outage") {
    let resolver = DependencyContainer.forPreview(relayOutage: true)
    resolver.resolveRequired(ServiceStatus.self).showOutageAlert = true
    return RootView(resolver)
}
