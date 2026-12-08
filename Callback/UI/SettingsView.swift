import SwiftDependencyInjection
import SwiftUI

/// The Settings tab: the session with Home Assistant (server, this device,
/// signing out). The trailing Debug button opens the debug tools.
struct SettingsView: View {
    private let resolver: DependencyContainer
    @ObservedObject private var state: AppState
    @ObservedObject private var calls: CallManager
    @ObservedObject private var history: CallHistory
    @State private var showingDebug = false
    @State private var confirmingSignOut = false

    init(_ resolver: DependencyContainer) {
        self.resolver = resolver
        state = resolver.resolveRequired()
        calls = resolver.resolveRequired()
        history = resolver.resolveRequired()
    }

    var body: some View {
        Form {
            Section {
                TextField("Name in Home Assistant", text: $state.deviceName)
                    .onSubmit { Task { await state.register() } }
                LabeledContent("Entity ID") {
                    Text(state.entityID ?? "Not added yet")
                        .textSelection(.enabled)
                }
                #if !os(macOS)
                Toggle("Show calls in Recents", isOn: $calls.showsCallsInRecents)
                #endif
            } header: {
                Text("This device")
            } footer: {
                #if os(macOS)
                Text("Use the entity ID to call this phone from automations.")
                #else
                Text("Use the entity ID to call this phone from automations. With \"Show calls in Recents\" on, calls with Home Assistant appear in the Phone app.")
                #endif
            }

            Section {
                Toggle("Save call audio", isOn: $history.savesCallAudio)
                if history.totalAudioBytes > 0 {
                    LabeledContent("Saved audio", value: ByteCountFormatter.string(
                        fromByteCount: Int64(history.totalAudioBytes), countStyle: .file))
                }
            } header: {
                Text("Calls")
            } footer: {
                Text("Keeps a recording of what's said on each call, encrypted and on this device only, so you can tap a line in Calls to hear it again. Recordings are deleted with their call.")
            }

            Section {
                LabeledContent("Server", value: state.session?.baseURL.host() ?? "")
                if state.session != nil {
                    LabeledContent("Connection") {
                        // A Label here stretches the row on iOS, so icon and text are laid out by hand.
                        HStack(spacing: 6) {
                            Image(systemName: isInsecure ? "exclamationmark.triangle.fill" : "lock.fill")
                            Text(isInsecure ? "Not encrypted" : "Encrypted")
                        }
                        .foregroundStyle(isInsecure ? Color.orange : Color.secondary)
                    }
                }
                LabeledContent("Status", value: state.registration)
                if state.registrationFailed {
                    Button("Retry") { Task { await state.register() } }
                }
            } header: {
                Text("Home Assistant")
            } footer: {
                if isInsecure {
                    Text("This server uses http, which isn't encrypted. People on the same network could see what's said on calls. Use https if you can, for example Home Assistant Cloud or a reverse proxy, then sign out and log in with the https address.")
                }
            }

            if !state.microphoneAllowed {
                Section {
                    Button("Allow microphone") { Task { await state.requestMicrophone() } }
                } footer: {
                    Text("Needed so Home Assistant can hear your answers.")
                }
            }

            Section {
                Button("Sign out", role: .destructive) { confirmingSignOut = true }
                    .alert("Sign out of Home Assistant?", isPresented: $confirmingSignOut) {
                        Button("Cancel", role: .cancel) {}
                        Button("Sign Out", role: .destructive) { Task { await state.signOut() } }
                    } message: {
                        Text("This phone is removed from Home Assistant, so it can't be called, and its call history is deleted.")
                    }
            } footer: {
                Text("Use the \"Test call\" button on this phone's device page in Home Assistant to try it.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showingDebug = true } label: {
                    Label("Debug", systemImage: "ladybug")
                }
            }
        }
        .navigationDestination(isPresented: $showingDebug) {
            DebugView(resolver)
        }
    }

    /// Signed in over plain http.
    private var isInsecure: Bool { state.session?.baseURL.scheme == "http" }
}

#Preview("Settings") {
    NavigationStack {
        SettingsView(.forPreview())
    }
}

#Preview("Registration failed") {
    NavigationStack {
        SettingsView(.forPreview(registrationFails: true))
    }
}

#Preview("Microphone not allowed") {
    NavigationStack {
        SettingsView(.forPreview(microphoneAllowed: false))
    }
}
