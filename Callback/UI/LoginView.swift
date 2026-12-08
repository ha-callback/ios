import AuthenticationServices
import SwiftDependencyInjection
import SwiftUI

/// The signed-out screen. iPhone and iPad can pair by scanning a QR code or
/// log in with Home Assistant; the Mac and Vision Pro only log in.
struct LoginView: View {
    private let resolver: DependencyContainer
    @ObservedObject private var state: AppState
    @StateObject private var viewModel: LoginViewModel
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var showingDebugLog = false

    init(_ resolver: DependencyContainer, viewModel: LoginViewModel? = nil) {
        self.resolver = resolver
        state = resolver.resolveRequired()
        _viewModel = StateObject(wrappedValue: viewModel ?? LoginViewModel(resolver))
    }

    private var busy: Bool { state.pairing || viewModel.signingIn }

    var body: some View {
        VStack(spacing: 32) {
            Spacer()
            welcome
            Spacer()
            buttons
        }
        .padding(24)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity)
        .toolbar { debugMenu }
        .navigationDestination(isPresented: $showingDebugLog) {
            DebugLogView(log: state.log)
        }
        .alert("Log in with Home Assistant", isPresented: $viewModel.askingForServer) {
            TextField(LoginViewModel.serverExample, text: $viewModel.serverText)
                .urlEntry()
            Button("Cancel", role: .cancel) {}
            Button("Continue") { Task { await signIn() } }
        } message: {
            Text("Enter your Home Assistant's address. Without http:// or https://, https is tried first. Its own login page opens next.")
        }
        // Closing the alert clears insecureServer before a button's action runs, so the
        // address reaches the buttons through `presenting`.
        .alert("Log in without encryption?", isPresented: Binding(
            get: { viewModel.insecureServer != nil }, set: { if !$0 { viewModel.insecureServer = nil } }
        ), presenting: viewModel.insecureServer) { url in
            Button("Cancel", role: .cancel) { viewModel.cancelInsecure() }
            Button("Continue with http", role: .destructive) { Task { await viewModel.continueInsecure(at: url) } }
        } message: { url in
            Text(LoginViewModel.insecureWarning(for: url))
        }
        .alert("Couldn't log in", isPresented: Binding(
            get: { viewModel.signInError != nil }, set: { if !$0 { viewModel.signInError = nil } }
        )) {
            Button("OK") { viewModel.signInError = nil }
        } message: { Text(viewModel.signInError ?? "") }
        #if os(iOS)
        .sheet(isPresented: $viewModel.scanning) {
            QRScannerSheet { text in
                Task { await viewModel.pair(link: text) }
            }
        }
        #endif
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Image(systemName: "phone.badge.waveform.fill")
                .font(.system(size: 56))
                .foregroundStyle(.orange)
                .symbolRenderingMode(.hierarchical)
            Text("Callback")
                .font(.largeTitle.bold())
            Text("Home Assistant calls you, asks a question and acts on your answer.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var buttons: some View {
        VStack(spacing: 12) {
            #if os(iOS)
            scanButton
                .buttonStyle(.borderedProminent)
            logInButton
                .buttonStyle(.bordered)
            Text("To get a QR code, open the Callback device in Home Assistant and press \"New pairing code\".")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
            #else
            logInButton
                .buttonStyle(.borderedProminent)
            #endif
        }
        .controlSize(.large)
        .disabled(busy)
    }

    private var logInButton: some View {
        Button {
            viewModel.logInWithHomeAssistant()
        } label: {
            HStack {
                Label("Log in with Home Assistant", systemImage: "person.badge.key")
                if viewModel.signingIn {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    #if os(iOS)
    /// Pair by scanning the QR code Home Assistant shows.
    private var scanButton: some View {
        Button {
            viewModel.scanQRCode()
        } label: {
            Label("Scan QR code", systemImage: "qrcode.viewfinder")
                .frame(maxWidth: .infinity)
        }
    }
    #endif

    private var debugMenu: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                ShareLink(
                    item: DebugLogFile(log: state.log, header: state.debugLogHeader),
                    preview: SharePreview("Callback debug log", image: Image(systemName: "doc.text"))
                ) {
                    Label("Share debug log", systemImage: "square.and.arrow.up")
                }
                Button {
                    showingDebugLog = true
                } label: {
                    Label("View debug log", systemImage: "doc.text.magnifyingglass")
                }
            } label: {
                Label("Debug", systemImage: "ladybug")
            }
        }
    }

    /// Log in on Home Assistant's own login page (see OAuthRequest).
    private func signIn() async {
        await viewModel.signIn { request in
            // Ephemeral: no "wants to use ... to sign in" prompt, and nothing
            // is shared with Safari. Password managers still fill the form.
            try await webAuthenticationSession.authenticate(
                using: request.authorizeURL,
                callbackURLScheme: OAuthRequest.callbackScheme,
                preferredBrowserSession: .ephemeral
            )
        }
    }
}

// Keyboard / autofill hints differ per platform (macOS has no keyboard types).
private extension View {
    @ViewBuilder
    func urlEntry() -> some View {
        #if os(macOS)
        self.autocorrectionDisabled()
        #else
        self.keyboardType(.URL)
            .textContentType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #endif
    }
}

#Preview("Signed out") {
    NavigationStack {
        LoginView(.forPreview(signedIn: false))
    }
}

#Preview("Warning about http") {
    let resolver = DependencyContainer.forPreview(signedIn: false)
    let viewModel = LoginViewModel(resolver)
    viewModel.insecureServer = URL(string: "http://homeassistant.local:8123")
    return NavigationStack {
        LoginView(resolver, viewModel: viewModel)
    }
}

#Preview("Asking for the address") {
    let resolver = DependencyContainer.forPreview(signedIn: false)
    let viewModel = LoginViewModel(resolver)
    viewModel.askingForServer = true
    return NavigationStack {
        LoginView(resolver, viewModel: viewModel)
    }
}
