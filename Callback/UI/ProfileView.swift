import SwiftDependencyInjection
import SwiftUI

/// The Profile tab: the session with Home Assistant (server, this device,
/// signing out). Debug tools are in the trailing menu.
struct ProfileView: View {
    private let resolver: DependencyContainer
    @ObservedObject private var state: AppState
    @State private var showingDebug = false

    init(_ resolver: DependencyContainer) {
        self.resolver = resolver
        state = resolver.resolveRequired()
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
            } header: {
                Text("This device")
            } footer: {
                Text("Use the entity ID to call this phone from automations.")
            }

            Section("Home Assistant") {
                LabeledContent("Server", value: state.session?.baseURL.host() ?? "")
                LabeledContent("Status", value: state.registration)
                if state.registrationFailed {
                    Button("Retry") { Task { await state.register() } }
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
                Button("Sign out", role: .destructive) { Task { await state.signOut() } }
            } footer: {
                Text("Use the \"Test call\" button on this phone's device page in Home Assistant to try it.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Profile")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { showingDebug = true } label: {
                        Label("Debug", systemImage: "ladybug")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .navigationDestination(isPresented: $showingDebug) {
            DebugView(resolver)
        }
    }
}

#Preview("Profile") {
    NavigationStack {
        ProfileView(.forPreview())
    }
}

#Preview("Registration failed") {
    NavigationStack {
        ProfileView(.forPreview(registrationFails: true))
    }
}

#Preview("Microphone not allowed") {
    NavigationStack {
        ProfileView(.forPreview(microphoneAllowed: false))
    }
}
