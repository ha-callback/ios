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
                Label("View debug log", systemImage: "doc.text.magnifyingglass")
            }
            ShareLink(
                item: DebugLogFile(log: log, header: state.debugLogHeader),
                preview: SharePreview("Callback debug log", image: Image(systemName: "doc.text"))
            ) {
                Label("Share debug log", systemImage: "square.and.arrow.up")
            }
        } header: {
            Text("Debug log")
        } footer: {
            Text("The log covers calls, push and pairing. It contains no passwords or tokens.")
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
