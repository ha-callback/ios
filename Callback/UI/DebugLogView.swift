import SwiftUI

/// "Share debug log" and "View debug log", for troubleshooting.
struct DebugLogSection: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Section {
            ShareLink(
                item: DebugLogFile(header: header),
                preview: SharePreview("Callback debug log", image: Image(systemName: "doc.text"))
            ) {
                Label("Share debug log", systemImage: "square.and.arrow.up")
            }
            NavigationLink {
                DebugLogView()
            } label: {
                Label("View debug log", systemImage: "doc.text.magnifyingglass")
            }
        } header: {
            Text("Debug")
        } footer: {
            Text("The log covers calls, push and pairing. It contains no passwords or tokens.")
        }
    }

    /// Context for whoever reads the log (no secrets).
    private var header: [String: String] {
        [
            "Device": HAClient.deviceDescription,
            "Server": state.session?.baseURL.host() ?? "not signed in",
            "Registration": state.registration,
            "Push token": PushManager.shared.token == nil ? "none" : "received",
            "APNs environment": APSEnvironment.isSandbox ? "sandbox" : "production",
            "Relay": RelayClient.url?.host() ?? "none (direct push)",
        ]
    }
}

struct DebugLogView: View {
    @State private var lines: [String] = DebugLog.shared.entries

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
                Button("Refresh") { lines = DebugLog.shared.entries }
            }
            ToolbarItem {
                Button("Clear", role: .destructive) {
                    DebugLog.shared.clear()
                    lines = []
                }
            }
        }
    }
}
