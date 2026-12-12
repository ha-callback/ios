import SwiftDependencyInjection
import SwiftUI

/// Troubleshooting tools, opened from the Debug button in Settings. Add new debug tools
/// here as sections.
struct DebugView: View {
    private let resolver: DependencyContainer

    init(_ resolver: DependencyContainer) {
        self.resolver = resolver
    }

    var body: some View {
        Form {
            DebugLogSection(resolver)
            FullLoggingSection(resolver)
            CrashTestSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Debug")
    }
}

/// "View debug log" and "Share debug log".
struct DebugLogSection: View {
    private let log: DebugLogging
    @ObservedObject private var state: AppState

    init(_ resolver: DependencyContainer) {
        log = resolver.resolveRequired()
        state = resolver.resolveRequired()
    }

    var body: some View {
        Section {
            NavigationLink {
                DebugLogView(log: log)
            } label: {
                Label("View debug log", image: "mdi.file-search-outline")
            }
            ShareLink(
                item: DebugLogFile(log: log, header: state.debugLogHeader),
                preview: SharePreview("Callback debug log", image: Image("mdi.file-document-outline"))
            ) {
                Label("Share debug log", image: "mdi.export-variant")
            }
        } header: {
            Text("Debug log")
        } footer: {
            Text("The log covers calls, push and sign-in. It contains no passwords or tokens.")
        }
    }
}

/// "Full logging for 30 minutes": what's said on calls, word for word.
struct FullLoggingSection: View {
    private let log: DebugLogging
    @ObservedObject private var fullLogging = FullLogging.shared

    init(_ resolver: DependencyContainer) {
        log = resolver.resolveRequired()
    }

    var body: some View {
        Section {
            // Re-read every few seconds so the switch turns off when time's up.
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                Toggle(isOn: Binding(get: { fullLogging.isOn }, set: setFullLogging)) {
                    Text("Full logging for 30 minutes")
                    if let until = fullLogging.until {
                        Text("Until \(until.formatted(date: .omitted, time: .shortened))")
                    }
                }
            }
        } header: {
            Text("Full logging")
        } footer: {
            Text("Normally the log only says how long each line on a call was. Turn this on to log exactly what was transcribed, word for word, so anyone you share the log with can read it. It turns itself off after 30 minutes.")
        }
    }

    private func setFullLogging(_ on: Bool) {
        if on {
            fullLogging.turnOn()
            log.log("debug", "full logging on for 30 minutes")
        } else {
            fullLogging.turnOff()
            log.log("debug", "full logging off")
        }
    }
}

/// "Test crash reporting": crashes the app on purpose, to check that crash
/// reports reach Firebase Crashlytics.
struct CrashTestSection: View {
    @State private var confirming = false

    var body: some View {
        Section {
            Button(role: .destructive) {
                confirming = true
            } label: {
                Label("Test crash reporting", image: "mdi.bug")
            }
            .disabled(!CrashReporting.isOn)
            .confirmationDialog("Crash Callback now?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Crash", role: .destructive) {
                    fatalError("Test crash from Settings > Debug")
                }
            } message: {
                Text("The app closes. Open it again to send the report.")
            }
        } header: {
            Text("Crash reporting")
        } footer: {
            Text(CrashReporting.isOn
                 ? "Reports are sent the next time the app opens and show in Firebase Crashlytics within a few minutes. Crashes while Xcode's debugger is attached aren't reported."
                 : "Crash reporting is off in this build: it has no Firebase config.")
        }
    }
}

struct DebugLogView: View {
    private let log: DebugLogging
    @State private var lines: [String]

    init(log: DebugLogging) {
        self.log = log
        _lines = State(initialValue: log.entries)
    }

    var body: some View {
        List {
            if lines.isEmpty {
                Text("Nothing logged yet.").foregroundStyle(.secondary)
            }
            ForEach(Array(lines.enumerated().reversed()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("Debug log")
        .toolbar {
            ToolbarItem {
                Button("Refresh") { lines = log.entries }
            }
            ToolbarItem {
                Button("Clear", role: .destructive) {
                    log.clear()
                    lines = []
                }
            }
        }
    }
}

#Preview("Debug") {
    NavigationStack {
        DebugView(.forPreview())
    }
}

#Preview("Debug log") {
    NavigationStack {
        DebugLogView(log: InMemoryDebugLog(lines: InMemoryDebugLog.sampleLines))
    }
}

#Preview("Empty debug log") {
    NavigationStack {
        DebugLogView(log: InMemoryDebugLog())
    }
}
