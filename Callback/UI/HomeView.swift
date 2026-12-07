import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var calls: CallManager

    var body: some View {
        Form {
            Section("Home Assistant") {
                LabeledContent("Server", value: state.session?.baseURL.host() ?? "")
                LabeledContent("Status", value: state.registration)
                TextField("Name in Home Assistant", text: $state.deviceName)
                    .onSubmit { Task { await state.register() } }
            }

            if !state.microphoneAllowed {
                Section {
                    Button("Allow microphone") { Task { await state.requestMicrophone() } }
                } footer: {
                    Text("Needed so Home Assistant can hear your answers.")
                }
            }

            if let caller = calls.activeCaller {
                Section("On a call with \(caller)") {
                    Button("Hang up", role: .destructive) { calls.endActiveCall() }
                }
            } else {
                Section {
                    Button {
                        Task {
                            if !state.microphoneAllowed { await state.requestMicrophone() }
                            calls.startCallToHomeAssistant()
                        }
                    } label: {
                        Label("Talk to Home Assistant", systemImage: "phone.arrow.up.right.fill")
                    }
                } footer: {
                    Text("Calls your Home Assistant's assistant. Ask anything it can do, like \"How many lights are on?\" The call stays open until you hang up or stay quiet.")
                }
            }

            if !calls.transcript.isEmpty {
                Section("Last call") {
                    ForEach(calls.transcript) { line in
                        HStack(alignment: .top) {
                            Image(systemName: line.role == "user" ? "person.fill" : "house.fill")
                                .foregroundStyle(line.role == "user" ? .blue : .orange)
                            Text(line.text)
                        }
                    }
                }
            }

            Section {
                Button("Register again") { Task { await state.register() } }
                Button("Sign out", role: .destructive) { Task { await state.signOut() } }
            } footer: {
                Text("Use the \"Test call\" button on this phone's device page in Home Assistant to try it.")
            }

            DebugLogSection()
        }
        .navigationTitle("Callback")
        .alert("Couldn't start the call", isPresented: Binding(
            get: { calls.callError != nil }, set: { if !$0 { calls.callError = nil } }
        )) {
            Button("OK") { calls.callError = nil }
        } message: { Text(calls.callError ?? "") }
    }
}
