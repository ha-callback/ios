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
            if state.session == nil {
                NavigationStack { LoginView(resolver) }
            } else {
                SignedInView(resolver)
            }
        }
        #if os(macOS)
        .onAppear { calls.openCallWindow = { openWindow(id: CallWindowID.value) } }
        #endif
        .onChange(of: scenePhase) { _, phase in
            // Keep the push token and device name fresh in Home Assistant.
            if phase == .active { Task { await state.register() } }
        }
        .onOpenURL { url in
            // "Sign in with Home Assistant" results go to the sign-in sheet,
            // not here; ignore one that arrives anyway (e.g. a stale page).
            guard url.host() != "auth-callback" else { return }
            // QR code scanned with the Camera app, or the link in Home
            // Assistant's pairing notification opened on this device.
            Task { await state.pair(link: url.absoluteString) }
        }
        .overlay {
            if state.pairing {
                ProgressView("Pairing with Home Assistant…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .alert("Couldn't pair", isPresented: Binding(
            get: { state.pairingError != nil }, set: { if !$0 { state.pairingError = nil } }
        )) {
            Button("OK") { state.pairingError = nil }
        } message: { Text(state.pairingError ?? "") }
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
