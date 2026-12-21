import SwiftDependencyInjection
import SwiftUI

/// The Settings tab: settings for the app as a whole (with a way to fix any
/// missing permission, which also badges the tab), then the homes this
/// device is signed in to, then Debug. "Add home" under the list of homes
/// opens the same sign-in as the first time; a home opens its own settings.
struct SettingsView: View {
    private let resolver: DependencyContainer
    @ObservedObject private var state: AppState
    @ObservedObject private var status: ServiceStatus
    #if !os(macOS)
    @ObservedObject private var calls: CallManager
    #endif
    @ObservedObject private var history: CallHistory
    @State private var adding = false
    @Environment(\.openURL) private var openURL

    init(_ resolver: DependencyContainer) {
        self.resolver = resolver
        state = resolver.resolveRequired()
        status = resolver.resolveRequired()
        #if !os(macOS)
        calls = resolver.resolveRequired()
        #endif
        history = resolver.resolveRequired()
    }

    #if os(macOS)
    static let microphoneRefusedText =
        "You turned the microphone off for Callback, so Home Assistant can't hear your answers. Turn it on in " +
        "System Settings > Privacy & Security > Microphone."
    #else
    static let microphoneRefusedText =
        "You turned the microphone off for Callback, so Home Assistant can't hear your answers. Turn on " +
        "Microphone in Settings."
    #endif

    /// The system's own settings for this app (the Mac: its microphone privacy pane).
    private func openMicrophoneSettings() {
        #if os(macOS)
        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        #else
        let address = UIApplication.openSettingsURLString
        #endif
        if let url = URL(string: address) { openURL(url) }
    }

    private var permissionsFooter: String {
        Self.permissionsFooter(microphoneRefused: state.microphoneRefused, notificationsAllowed: state.notificationsAllowed)
    }

    /// How to fix whatever is off; once everything is on, what the section is for.
    static func permissionsFooter(microphoneRefused: Bool, notificationsAllowed: Bool) -> String {
        var lines: [String] = []
        if microphoneRefused { lines.append(microphoneRefusedText) }
        #if os(macOS)
        if !notificationsAllowed {
            lines.append("Turn on notifications for Callback in System Settings.")
        }
        #endif
        if lines.isEmpty {
            #if os(macOS)
            lines.append("Both are needed for calls to ring and work.")
            #else
            lines.append("Calls ring through the system's call screen, so they need no notification permission.")
            #endif
        }
        return lines.joined(separator: " ")
    }

    var body: some View {
        Form {
            if status.relayOutage {
                OutageBanner()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            #if !os(macOS)
            Section {
                Toggle("Show calls in Recents", isOn: $calls.showsCallsInRecents)
            } footer: {
                Text("With this on, calls with Home Assistant appear in the Phone app.")
            }
            #endif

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
                PermissionRow(
                    title: "Microphone",
                    detail: "Lets Home Assistant hear your answers.",
                    icon: "mdi.microphone",
                    allowed: state.microphoneAllowed,
                    action: state.microphoneRefused ? "Open Settings" : "Allow"
                ) {
                    if state.microphoneRefused {
                        openMicrophoneSettings()
                    } else {
                        Task { await state.requestMicrophone() }
                    }
                }
                #if os(macOS)
                PermissionRow(
                    title: "Notifications",
                    detail: "Calls ring as notifications on the Mac.",
                    icon: "mdi.bell",
                    allowed: state.notificationsAllowed,
                    action: "Open Settings"
                ) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        openURL(url)
                    }
                }
                #endif
            } header: {
                Text("Permissions")
            } footer: {
                Text(permissionsFooter)
            }

            Section {
                ForEach(state.homes) { home in
                    NavigationLink(value: home.id) {
                        HomeRow(home: home, status: state.status(of: home))
                    }
                }
                Button("Add home") { adding = true }
            } header: {
                Text("Homes")
            } footer: {
                Text("Home Assistant calls this device through any of these homes. Tap a home to change how this device appears in it.")
            }

            Section {
                NavigationLink {
                    DebugView(resolver)
                } label: {
                    Label("Debug", image: "mdi.bug")
                }
            } footer: {
                Text(AppVersion.text(Bundle.main.infoDictionary))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .navigationDestination(for: String.self) { id in
            HomeDetailView(resolver, homeID: id)
        }
        .sheet(isPresented: $adding) {
            NavigationStack {
                LoginView(resolver)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { adding = false }
                        }
                    }
            }
        }
        // Signed in to a new home (or again to one): close the sheet.
        .onChange(of: state.homes) { old, new in
            if adding, new.count > old.count || new.map(\.session) != old.map(\.session) { adding = false }
        }
    }
}

private struct HomeRow: View {
    let home: Home
    let status: HomeStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(home.title).font(.headline)
            Text(home.session.baseURL.host() ?? "")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(status.text)
                .font(.caption)
                .foregroundStyle(status.failed ? Color.orange : Color.secondary)
        }
        .padding(.vertical, 2)
    }
}

/// One home: how this device appears in it, and signing out of it.
struct HomeDetailView: View {
    private let homeID: String
    @ObservedObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var deviceName = ""
    @State private var entityID = ""
    @State private var saving = false
    @State private var error: String?
    @State private var confirmingRemove = false
    /// When the test call Home Assistant was asked for should ring.
    @State private var testCallAt: Date?
    @State private var testCallError: String?

    init(_ resolver: DependencyContainer, homeID: String) {
        self.homeID = homeID
        state = resolver.resolveRequired()
    }

    private var home: Home? { state.homes.first { $0.id == homeID } }

    var body: some View {
        Form {
            if let home {
                let status = state.status(of: home)
                Section {
                    TextField("Name in Home Assistant", text: $deviceName)
                        .onSubmit { save { await state.rename(homeID, to: deviceName) } }
                    TextField("Entity ID", text: $entityID)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit { save { await state.setEntityID(homeID, to: entityID) } }
                        .disabled(home.entityID == nil)
                } header: {
                    Text("This device")
                } footer: {
                    Text("Automations call this device by its entity ID, or by the person you're signed in as. Press return to save a change.")
                }

                Section {
                    LabeledContent("Server", value: home.session.baseURL.host() ?? "")
                    LabeledContent("Connection") {
                        // A Label here stretches the row on iOS, so icon and text are laid out by hand.
                        HStack(spacing: 6) {
                            Image(isInsecure(home) ? "mdi.alert" : "mdi.lock")
                            Text(isInsecure(home) ? "Not encrypted" : "Encrypted")
                        }
                        .foregroundStyle(isInsecure(home) ? Color.orange : Color.secondary)
                    }
                    if let user = home.userName {
                        LabeledContent("Signed in as", value: user)
                    }
                    LabeledContent("Status", value: status.text)
                    if let relay = status.relayText {
                        LabeledContent("Push relay", value: relay)
                    }
                    if status.failed {
                        Button("Retry") { Task { await state.register(homeID) } }
                    }
                } header: {
                    Text("Home Assistant")
                } footer: {
                    if isInsecure(home) {
                        Text("This server uses http, which isn't encrypted. People on the same network could see what's said on calls. Use https if you can, for example Home Assistant Cloud or a reverse proxy, then sign out and add the home again with the https address.")
                    }
                }

                if status.registered {
                    Section {
                        testCallButton
                    } header: {
                        Text("Test call")
                    } footer: {
                        Text("Home Assistant rings this device in \(AppState.testCallDelay) seconds, so you can lock it first and check it rings like a real call. There's also a \"Test call\" button on this device's page in Home Assistant.")
                    }
                }

                Section {
                    Button("Sign out of \(home.title)", role: .destructive) { confirmingRemove = true }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(home?.title ?? "Home")
        .disabled(saving)
        .onAppear(perform: load)
        .onChange(of: home) { _, _ in load() }
        .alert("Couldn't save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil; load() }
        } message: { Text(error ?? "") }
        .alert("Couldn't ask for a test call", isPresented: Binding(get: { testCallError != nil }, set: { if !$0 { testCallError = nil } })) {
            Button("OK") { testCallError = nil }
        } message: { Text(testCallError ?? "") }
        .alert("Sign out of \(home?.title ?? "this home")?", isPresented: $confirmingRemove) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) {
                Task {
                    await state.remove(homeID)
                    dismiss()
                }
            }
        } message: {
            Text("This device is removed from that Home Assistant, so it can't call this device any more.")
        }
    }

    /// "Ring me in 30 seconds", then a countdown until it rings.
    private var testCallButton: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = testCallAt.map { Int($0.timeIntervalSince(context.date).rounded(.up)) } ?? 0
            Button(action: scheduleTestCall) {
                HStack(spacing: 8) {
                    Image("mdi.phone-incoming")
                    Text(left > 0 ? "Ringing in \(left) s" : "Ring me in \(AppState.testCallDelay) seconds")
                        .monospacedDigit()
                }
            }
            .disabled(saving)
        }
    }

    private func scheduleTestCall() {
        saving = true
        Task {
            if let message = await state.scheduleTestCall(homeID) {
                testCallError = message.prefix(1).uppercased() + message.dropFirst()
            } else {
                testCallAt = .now.addingTimeInterval(TimeInterval(AppState.testCallDelay))
            }
            saving = false
        }
    }

    private func load() {
        guard let home, !saving else { return }
        deviceName = home.deviceName
        entityID = home.entityID ?? ""
    }

    private func save(_ change: @escaping () async -> String?) {
        saving = true
        Task {
            error = await change()
            saving = false
            if error == nil { load() }
        }
    }

    private func isInsecure(_ home: Home) -> Bool { home.session.baseURL.scheme == "http" }
}

#Preview("Settings") {
    NavigationStack {
        SettingsView(.forPreview(homes: [.preview, .previewBeach]))
    }
}

#Preview("Relay outage") {
    NavigationStack {
        SettingsView(.forPreview(relayOutage: true))
    }
}

#Preview("Home") {
    NavigationStack {
        HomeDetailView(.forPreview(), homeID: Home.preview.id)
    }
}

#Preview("Registration failed") {
    NavigationStack {
        HomeDetailView(.forPreview(registrationFails: true), homeID: Home.preview.id)
    }
}

#Preview("Microphone not allowed") {
    NavigationStack {
        SettingsView(.forPreview(microphoneAllowed: false))
    }
}

/// One permission: what it's for, then a tick once it's allowed or a button to allow it.
private struct PermissionRow: View {
    let title: String
    let detail: String
    let icon: String
    let allowed: Bool
    let action: String
    let allow: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(icon)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if allowed {
                Image("mdi.check-circle")
                    .foregroundStyle(.tint)
                    .accessibilityLabel("On")
            } else {
                Button(action, action: allow)
                    .buttonStyle(.borderless)
            }
        }
    }
}
