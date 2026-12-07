import SwiftDependencyInjection
import SwiftUI

/// The Sessions tab: past calls with Home Assistant, newest first, and the
/// call in progress.
struct SessionsView: View {
    @ObservedObject private var history: CallHistory
    @State private var confirmingClear = false

    init(_ resolver: DependencyContainer) {
        history = resolver.resolveRequired()
    }

    var body: some View {
        Group {
            if history.records.isEmpty && history.current == nil {
                ContentUnavailableView(
                    "No calls yet",
                    systemImage: "phone",
                    description: Text("Calls with Home Assistant appear here, with what was said.")
                )
            } else {
                list
            }
        }
        .navigationTitle("Sessions")
        .navigationDestination(for: CallRecord.ID.self) { id in
            SessionDetailView(history: history, id: id)
        }
        .toolbar {
            if !history.records.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Clear", role: .destructive) { confirmingClear = true }
                        // On the button, so the popover points at it.
                        .confirmationDialog(
                            "Delete all sessions?", isPresented: $confirmingClear, titleVisibility: .visible
                        ) {
                            Button("Delete All", role: .destructive) { history.clear() }
                        } message: {
                            Text("What was said on past calls is removed from this device.")
                        }
                }
            }
        }
    }

    private var list: some View {
        List {
            if let current = history.current {
                Section("Now") {
                    NavigationLink(value: current.id) {
                        SessionRow(record: current, live: true)
                    }
                }
            }
            if !history.records.isEmpty {
                Section("Earlier") {
                    ForEach(history.records) { record in
                        NavigationLink(value: record.id) {
                            SessionRow(record: record, live: false)
                        }
                    }
                    .onDelete { history.delete(at: $0) }
                }
            }
        }
    }
}

/// A call in the list: who, when, how long, and how it started.
private struct SessionRow: View {
    let record: CallRecord
    let live: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(record.caller).font(.headline)
                Spacer()
                if live {
                    Label("On call", systemImage: "phone.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                } else {
                    Text(record.startedAt, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
    }

    private var summary: String {
        var parts: [String] = []
        if let info = record.info { parts.append(info.triggerDescription) }
        if let duration = record.duration { parts.append(SessionDetailView.format(duration)) }
        parts.append(record.lines.first?.text ?? "Nothing was said.")
        return parts.joined(separator: " · ")
    }
}

/// What was said on one call, as a conversation.
struct SessionDetailView: View {
    @ObservedObject var history: CallHistory
    let id: CallRecord.ID

    var body: some View {
        Group {
            if let record = history.record(id: id) {
                transcript(record)
                    .navigationTitle(record.caller)
            } else {
                ContentUnavailableView("Session deleted", systemImage: "trash")
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func transcript(_ record: CallRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(header(record))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                if let info = record.info {
                    InfoCard(info: info)
                }
                if record.lines.isEmpty {
                    Text("Nothing was said on this call.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                }
                ForEach(record.lines) { line in
                    Bubble(line: line)
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
    }

    private func header(_ record: CallRecord) -> String {
        let start = record.startedAt.formatted(date: .abbreviated, time: .shortened)
        guard let duration = record.duration else { return "\(start) · in progress" }
        return "\(start) · \(Self.format(duration))"
    }

    /// e.g. "41 s", "2 min 5 s".
    static func format(_ duration: TimeInterval) -> String {
        Duration.seconds(duration.rounded())
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }

    /// How the call started and which assistant answered.
    private struct InfoCard: View {
        let info: CallInfo

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                row("Started by", "\(info.triggerDescription) (\(info.trigger))")
                if let assistant = info.assistant {
                    row("Assistant", assistant.name)
                    if let agent = assistant.conversationAgent { row("Conversation agent", agent) }
                    if let stt = assistant.speechToText { row("Speech to text", stt) }
                    if let tts = assistant.textToSpeech { row("Text to speech", tts) }
                    if let language = assistant.language { row("Language", language) }
                }
            }
            .font(.footnote)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }

        private func row(_ label: String, _ value: String) -> some View {
            HStack(alignment: .firstTextBaseline) {
                Text(label).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(value).multilineTextAlignment(.trailing)
            }
        }
    }

    private struct Bubble: View {
        let line: CallRecord.Line

        private var fromCaller: Bool { line.role == "user" }

        var body: some View {
            HStack {
                if fromCaller { Spacer(minLength: 48) }
                Text(line.text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .foregroundStyle(fromCaller ? Color.white : Color.primary)
                    .background(
                        fromCaller ? Color.blue : Color.secondary.opacity(0.15),
                        in: RoundedRectangle(cornerRadius: 18)
                    )
                if !fromCaller { Spacer(minLength: 48) }
            }
        }
    }
}

#Preview("Sessions") {
    NavigationStack {
        SessionsView(.forPreview())
    }
}

#Preview("On a call") {
    let resolver = DependencyContainer.forPreview()
    resolver.resolveRequired(CallManager.self).showForPreview(
        caller: "Home Assistant",
        transcript: CallManager.Line.previewTranscript,
        info: CallInfo(trigger: "callback.ask_question", assistant: .preview)
    )
    _ = resolver.resolveRequired(CallHistory.self)
    return NavigationStack {
        SessionsView(resolver)
    }
}

#Preview("No sessions") {
    NavigationStack {
        SessionsView(.forPreview(callHistory: []))
    }
}

#Preview("Session") {
    let resolver = DependencyContainer.forPreview()
    let history = resolver.resolveRequired(CallHistory.self)
    return NavigationStack {
        SessionDetailView(history: history, id: history.records[0].id)
    }
}
