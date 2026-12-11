import SwiftDependencyInjection
import SwiftUI

/// The Calls tab: past calls with Home Assistant, newest first, and the
/// call in progress.
struct CallsView: View {
    @ObservedObject private var history: CallHistory
    @ObservedObject private var calls: CallManager
    @State private var confirmingClear = false

    init(_ resolver: DependencyContainer) {
        history = resolver.resolveRequired()
        calls = resolver.resolveRequired()
    }

    var body: some View {
        Group {
            if history.records.isEmpty && history.current == nil {
                ContentUnavailableView(
                    "No calls yet",
                    image: "mdi.phone-outline",
                    description: Text("Calls with Home Assistant appear here, with what was said.")
                )
            } else {
                list
            }
        }
        .navigationTitle("Calls")
        .navigationDestination(for: CallRecord.ID.self) { id in
            CallDetailView(history: history, calls: calls, id: id)
        }
        .toolbar {
            if !history.records.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Clear", role: .destructive) { confirmingClear = true }
                        // On the button, so the popover points at it.
                        .confirmationDialog(
                            "Delete all calls?", isPresented: $confirmingClear, titleVisibility: .visible
                        ) {
                            Button("Delete All", role: .destructive) { history.clear() }
                        } message: {
                            Text("What was said on past calls, and any saved audio, is removed from this device.")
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
                        CallRow(record: current, live: true)
                    }
                }
            }
            if !history.records.isEmpty {
                Section("Earlier") {
                    ForEach(history.records) { record in
                        NavigationLink(value: record.id) {
                            CallRow(record: record, live: false)
                        }
                    }
                    .onDelete { history.delete(at: $0) }
                }
            }
        }
    }
}

/// A call in the list: who, when, how long, and how it started.
private struct CallRow: View {
    let record: CallRecord
    let live: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(record.isOutgoing ? "mdi.phone-outgoing" : "mdi.phone-incoming")
                .font(.title2)
                .foregroundStyle(record.isOutgoing ? Color.green : Color.homeAssistantBlue)
                .accessibilityLabel(record.isOutgoing ? "Outgoing call" : "Incoming call")
            details
        }
        .padding(.vertical, 2)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(record.caller).font(.headline)
                Spacer()
                if live {
                    Label("On call", image: "mdi.phone")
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
    }

    private var summary: String {
        var parts: [String] = []
        // The call's subject ("Question"), else what placed it.
        if let info = record.info { parts.append(info.subject ?? info.triggerDescription) }
        if let duration = record.duration { parts.append(CallDetailView.format(duration)) }
        parts.append(record.lines.first?.text ?? "Nothing was said.")
        return parts.joined(separator: " · ")
    }
}

/// What was said on one call, as a conversation. With saved audio, tap a
/// line to hear it again.
struct CallDetailView: View {
    @ObservedObject var history: CallHistory
    @ObservedObject var calls: CallManager
    let id: CallRecord.ID
    @StateObject private var player = ClipPlayer()

    var body: some View {
        Group {
            if let record = history.record(id: id) {
                transcript(record)
                    .navigationTitle(record.caller)
            } else {
                ContentUnavailableView("Call deleted", image: "mdi.delete-outline")
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onDisappear { player.stop() }
        // A call takes over the audio.
        .onChange(of: calls.activeCaller != nil) { _, onCall in
            if onCall { player.stop(releaseAudio: false) }
        }
    }

    private func transcript(_ record: CallRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(header(record))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                AudioCard(record: record, totalBytes: history.totalAudioBytes, live: history.current?.id == record.id)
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
                    Bubble(line: line, player: player) {
                        player.toggle(line.id, audio: history.audio(for: line))
                    }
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

    /// How much audio this call kept, and all calls together.
    private struct AudioCard: View {
        let record: CallRecord
        let totalBytes: Int
        let live: Bool

        var body: some View {
            Label(text, image: record.linesWithAudio > 0 ? "mdi.waveform" : "mdi.volume-off")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        }

        private var text: String {
            if live { return "Audio is saved when the call ends, if \"Save call audio\" is on." }
            guard record.linesWithAudio > 0 else { return "No audio saved for this call." }
            let lines = record.linesWithAudio == 1 ? "1 line" : "\(record.linesWithAudio) lines"
            return "Audio saved for \(lines): \(bytes(record.audioBytes)). All calls: \(bytes(totalBytes)). Tap a line to play it."
        }

        private func bytes(_ count: Int) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
        }
    }

    private struct Bubble: View {
        let line: CallRecord.Line
        @ObservedObject var player: ClipPlayer
        let play: () -> Void

        private var playing: Bool { player.playing == line.id }

        private var fromCaller: Bool { line.role == "user" }
        private var hasAudio: Bool { line.audioBytes != nil }

        var body: some View {
            HStack {
                if fromCaller { Spacer(minLength: 48) }
                Button(action: play) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.text)
                            .multilineTextAlignment(.leading)
                        if hasAudio {
                            Image(playing ? "mdi.stop-circle" : "mdi.play-circle")
                                .symbolEffect(.pulse, isActive: playing)
                                .foregroundStyle(fromCaller ? Color.white.opacity(0.9) : Color.accentColor)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .foregroundStyle(fromCaller ? Color.white : Color.primary)
                    .background(
                        fromCaller ? Color.blue : Color.secondary.opacity(0.15),
                        in: RoundedRectangle(cornerRadius: 18)
                    )
                    .overlay {
                        if playing {
                            RoundedRectangle(cornerRadius: 18).strokeBorder(Color.accentColor, lineWidth: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
                // The bar sits under the bubble, as wide as it.
                .padding(.bottom, playing ? 12 : 0)
                .overlay(alignment: .bottom) {
                    if playing {
                        TimelineView(.animation) { _ in
                            ProgressView(value: player.progress)
                        }
                        .padding(.horizontal, 8)
                        .accessibilityLabel("Playing")
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: playing)
                .disabled(!hasAudio)
                .accessibilityHint(hasAudio ? (playing ? "Stops playing" : "Plays what was said") : "")
                if !fromCaller { Spacer(minLength: 48) }
            }
        }
    }
}

#Preview("Calls") {
    NavigationStack {
        CallsView(.forPreview())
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
        CallsView(resolver)
    }
}

#Preview("No calls") {
    NavigationStack {
        CallsView(.forPreview(callHistory: []))
    }
}

#Preview("Call") {
    let resolver = DependencyContainer.forPreview()
    let history = resolver.resolveRequired(CallHistory.self)
    return NavigationStack {
        CallDetailView(history: history, calls: resolver.resolveRequired(), id: history.records[0].id)
    }
}
