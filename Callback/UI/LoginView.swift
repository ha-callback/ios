import AuthenticationServices
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var state: AppState
    #if os(macOS)
    @EnvironmentObject private var calls: CallManager
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        NavigationStack {
            if state.session == nil { LoginView() } else { HomeView() }
        }
        #if os(macOS)
        .onAppear { calls.openCallWindow = { openWindow(id: CallWindowID.value) } }
        #endif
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
    }
}

struct LoginView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    @State private var serverText = "http://homeassistant.local:8123"
    @State private var signingIn = false
    @State private var signInError: String?
    @State private var scanning = false

    var body: some View {
        Form {
            Section {
                #if os(iOS)
                Button {
                    scanning = true
                } label: {
                    Label("Scan pairing QR code", systemImage: "qrcode.viewfinder")
                }
                .disabled(state.pairing || signingIn)
                #endif
                PasteButton(payloadType: String.self) { strings in
                    guard let link = strings.first else { return }
                    Task { @MainActor in await state.pair(link: link.trimmingCharacters(in: .whitespacesAndNewlines)) }
                }
                .disabled(state.pairing || signingIn)
            } header: {
                Text("Pair without a password")
            } footer: {
                Text(pairingHelp)
            }

            Section {
                TextField("Server URL", text: $serverText)
                    .urlEntry()
                    .onSubmit { Task { await signIn() } }
                Button {
                    Task { await signIn() }
                } label: {
                    HStack {
                        Label("Sign in with Home Assistant", systemImage: "person.badge.key")
                        if signingIn {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(signingIn || state.pairing)
            } header: {
                Text("Or sign in with your Home Assistant account")
            } footer: {
                Text("Opens your Home Assistant's own login page. Any login method it uses works, including two-factor authentication. Your password is never seen by this app.")
            }

            DebugLogSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Callback")
        .alert("Couldn't sign in", isPresented: Binding(
            get: { signInError != nil }, set: { if !$0 { signInError = nil } }
        )) {
            Button("OK") { signInError = nil }
        } message: { Text(signInError ?? "") }
        #if os(iOS)
        .sheet(isPresented: $scanning) {
            QRScannerSheet { text in
                scanning = false
                Task { await state.pair(link: text) }
            }
        }
        #endif
    }

    private var pairingHelp: String {
        #if os(iOS)
        return "In Home Assistant open the Callback device, press \"New pairing code\" and scan the QR code. No password needed."
        #else
        return "In Home Assistant open the Callback device and press \"New pairing code\". Open the link in the notification that appears on this device, or copy it and paste it here."
        #endif
    }

    /// OAuth sign-in on Home Assistant's own login page (see OAuthRequest).
    private func signIn() async {
        guard !signingIn else { return }
        guard let url = LoginAPI.normalize(serverText) else {
            signInError = "Enter your Home Assistant URL, for example http://homeassistant.local:8123"
            return
        }
        signingIn = true
        defer { signingIn = false }
        do {
            try await LoginAPI.checkServer(baseURL: url)
            let request = OAuthRequest(baseURL: url)
            // Ephemeral: no "wants to use ... to sign in" prompt, and nothing
            // is shared with Safari. Password managers still fill the form.
            let callback = try await webAuthenticationSession.authenticate(
                using: request.authorizeURL,
                callbackURLScheme: OAuthRequest.callbackScheme,
                preferredBrowserSession: .ephemeral
            )
            await state.signedIn(try await request.complete(with: callback))
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return  // the user closed the sheet
        } catch is URLError {
            signInError = "Couldn't reach Home Assistant at \(url.host() ?? serverText). If that's a local " +
                "address, connect this device to the same network (and allow Local Network access for " +
                "Callback in Settings); away from home, use your remote URL."
        } catch {
            signInError = error.localizedDescription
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
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        #endif
    }
}
