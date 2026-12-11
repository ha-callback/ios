import CryptoKit
import Combine
import Foundation
import SwiftDependencyInjection

/// One call with Home Assistant, and what was said on it.
struct CallRecord: Codable, Identifiable, Equatable {
    struct Line: Codable, Identifiable, Equatable {
        var id = UUID()
        /// "assistant" (Home Assistant) or "user" (the person on the phone).
        let role: String
        let text: String
        /// Bytes of saved audio for this line (sealed AAC), or nil if none.
        var audioBytes: Int?
    }

    let id: UUID
    let caller: String
    let startedAt: Date
    var endedAt: Date?
    var lines: [Line]
    /// Why the call was placed and which assistant answered; nil for calls
    /// before Home Assistant sent it.
    var info: CallInfo?
    /// This device called Home Assistant; nil for calls saved before this
    /// was kept.
    var outgoing: Bool?

    /// This device placed the call. Older calls go by what Home Assistant
    /// said started it.
    var isOutgoing: Bool { outgoing ?? (info?.trigger == "app") }

    var duration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }

    /// Saved audio for the whole call, in bytes.
    var audioBytes: Int { lines.reduce(0) { $0 + ($1.audioBytes ?? 0) } }
    var linesWithAudio: Int { lines.filter { $0.audioBytes != nil }.count }

    /// Whether the person on the phone said anything.
    var userSpoke: Bool {
        lines.contains { $0.role == "user" && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// Sent by Home Assistant when a call connects (`call_info`).
struct CallInfo: Codable, Equatable {
    struct Assistant: Codable, Equatable {
        var name: String
        var language: String?
        var conversationAgent: String?
        var speechToText: String?
        var textToSpeech: String?
    }

    /// The action that placed the call, e.g. "callback.ask_question",
    /// "test_call" or "app" (this phone called).
    var trigger: String
    var assistant: Assistant?
    /// The home's name (integration 0.17+).
    var home: String?
    /// What the call is about, e.g. "Question" (integration 0.17+; not for
    /// calls from this device).
    var subject: String?

    init(trigger: String, assistant: Assistant? = nil, home: String? = nil, subject: String? = nil) {
        self.trigger = trigger
        self.assistant = assistant
        self.home = home
        self.subject = subject
    }

    init?(message: [String: Any]) {
        guard let trigger = message["trigger"] as? String else { return nil }
        self.trigger = trigger
        home = message["home"] as? String
        subject = message["subject"] as? String
        if let a = message["assistant"] as? [String: Any], let name = a["name"] as? String {
            assistant = Assistant(
                name: name,
                language: a["language"] as? String,
                conversationAgent: a["conversation_agent"] as? String,
                speechToText: a["speech_to_text"] as? String,
                textToSpeech: a["text_to_speech"] as? String
            )
        }
    }

    /// The trigger in plain words.
    var triggerDescription: String {
        switch trigger {
        case "app": "You called"
        case "test_call": "Test call"
        case "callback.announce", "assist_satellite.announce": "Announcement"
        case "callback.ask_question", "assist_satellite.ask_question": "Question"
        case "callback.start_conversation", "assist_satellite.start_conversation": "Conversation"
        default: "Other"
        }
    }
}

/// How a call is named while it rings: "Sunny Villa · Question".
enum CallDisplay {
    static func name(caller: String, subject: String?) -> String {
        guard let subject, !subject.isEmpty else { return caller }
        return "\(caller) · \(subject)"
    }
}

/// Where the call history is kept between launches.
protocol CallHistoryStore: Sendable {
    func load() -> [CallRecord]
    func save(_ records: [CallRecord])
}

/// The history as an encrypted file in Application Support, on this device
/// only.
///
/// The JSON is sealed with AES-GCM under a 256-bit key kept in the keychain
/// (this device only, readable after the first unlock, like the session:
/// calls are answered from the lock screen). The file also gets the matching
/// file protection where the platform has it. A file that can't be opened
/// (no key, or a different one) reads as no history and is replaced on the
/// next save.
struct FileCallHistoryStore: CallHistoryStore {
    let fileURL: URL?
    private let key: SymmetricKey

    init(fileURL: URL? = FileCallHistoryStore.defaultURL, key: SymmetricKey = FileCallHistoryStore.keychainKey()) {
        self.fileURL = fileURL
        self.key = key
    }

    static var defaultURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "call-history.sealed")
    }

    private static let keychainAccount = "call_history_key"

    /// The history's key from the keychain, made on first use.
    static func keychainKey() -> SymmetricKey {
        if let data = Keychain.load(keychainAccount), data.count == 32 {
            return SymmetricKey(data: data)
        }
        let key = SymmetricKey(size: .bits256)
        Keychain.save(key.withUnsafeBytes { Data($0) }, for: keychainAccount)
        return key
    }

    func load() -> [CallRecord] {
        guard let fileURL,
              let sealed = try? Data(contentsOf: fileURL),
              let box = try? AES.GCM.SealedBox(combined: sealed),
              let json = try? AES.GCM.open(box, using: key)
        else { return [] }
        return (try? JSONDecoder().decode([CallRecord].self, from: json)) ?? []
    }

    func save(_ records: [CallRecord]) {
        guard let fileURL,
              let json = try? JSONEncoder().encode(records),
              let sealed = try? AES.GCM.seal(json, using: key).combined
        else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        #if os(macOS)
        try? sealed.write(to: fileURL, options: .atomic)
        #else
        try? sealed.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #endif
    }
}

/// Records each call (caller, start, end and transcript) by watching the
/// call manager, and keeps the most recent ones. With "Save call audio" on,
/// each line's audio is kept too (see CallAudioStore).
@MainActor
final class CallHistory: ObservableObject {
    /// Finished calls, newest first.
    @Published private(set) var records: [CallRecord]
    /// The call in progress, if any.
    @Published private(set) var current: CallRecord?
    /// Keep each call's audio (a setting, on by default). Switching it off
    /// stops saving; audio already saved goes when its call is deleted.
    @Published var savesCallAudio: Bool {
        didSet { settings.savesCallAudio = savesCallAudio }
    }

    static let limit = 100

    private let store: CallHistoryStore
    private let audio: CallAudioStore
    private let settings: DeviceSettings
    private let now: () -> Date
    private var subscriptions: Set<AnyCancellable> = []
    private weak var calls: CallManager?
    /// Audio paired with lines of the call in progress, by line index.
    private var currentAudio: [Int: RecordedAudio] = [:]

    init(calls: CallManager, store: CallHistoryStore, audio: CallAudioStore, settings: DeviceSettings,
         now: @escaping () -> Date = Date.init) {
        self.store = store
        self.audio = audio
        self.settings = settings
        self.now = now
        self.calls = calls
        savesCallAudio = settings.savesCallAudio
        records = store.load()
        // @Published sends the new value as it's set, on the main thread.
        calls.$activeCaller
            .sink { [weak self] caller in MainActor.assumeIsolated { self?.callerChanged(caller) } }
            .store(in: &subscriptions)
        calls.$transcript
            .sink { [weak self] lines in MainActor.assumeIsolated { self?.transcriptChanged(lines) } }
            .store(in: &subscriptions)
        calls.$callInfo
            .sink { [weak self] info in MainActor.assumeIsolated { self?.current?.info = info ?? self?.current?.info } }
            .store(in: &subscriptions)
        calls.$lineAudio
            .sink { [weak self] audio in MainActor.assumeIsolated { self?.currentAudio = audio } }
            .store(in: &subscriptions)
    }

    convenience init(_ resolver: DependencyContainer) {
        self.init(calls: resolver.resolveRequired(), store: resolver.resolveRequired(),
                  audio: resolver.resolveRequired(), settings: resolver.resolveRequired())
    }

    /// Saved audio for all calls, in bytes.
    var totalAudioBytes: Int { records.reduce(0) { $0 + $1.audioBytes } }

    /// A line's saved audio, as .m4a bytes.
    func audio(for line: CallRecord.Line) -> Data? {
        line.audioBytes == nil ? nil : audio.load(line.id)
    }

    /// A finished call, or the one in progress.
    func record(id: CallRecord.ID) -> CallRecord? {
        current?.id == id ? current : records.first { $0.id == id }
    }

    func delete(at offsets: IndexSet) {
        deleteAudio(of: offsets.map { records[$0] })
        records.remove(atOffsets: offsets)
        store.save(records)
    }

    func clear() {
        records = []
        store.save(records)
        audio.deleteAll()
    }

    private func deleteAudio(of removed: [CallRecord]) {
        let ids = removed.flatMap { $0.lines.filter { $0.audioBytes != nil }.map(\.id) }
        if !ids.isEmpty { audio.delete(ids) }
    }

    private func callerChanged(_ caller: String?) {
        if let caller {
            guard current == nil else { return }
            current = CallRecord(id: UUID(), caller: caller, startedAt: now(), lines: [],
                                 outgoing: calls?.activeCallIsOutgoing ?? false)
        } else if var finished = current {
            current = nil
            let heard = currentAudio
            currentAudio = [:]
            // Nothing to look back on if they didn't say anything.
            guard finished.userSpoke else { return }
            finished.endedAt = now()
            records.insert(finished, at: 0)
            if records.count > Self.limit {
                deleteAudio(of: Array(records[Self.limit...]))
                records.removeLast(records.count - Self.limit)
            }
            store.save(records)
            if savesCallAudio { saveAudio(heard, of: finished) }
        }
    }

    /// Encode and seal the call's audio off the main thread, then note
    /// which lines have it.
    private func saveAudio(_ heard: [Int: RecordedAudio], of record: CallRecord) {
        let clips = heard.compactMap { index, clip in
            record.lines.indices.contains(index) ? (record.lines[index].id, clip) : nil
        }
        guard !clips.isEmpty else { return }
        let audio = audio
        Task.detached(priority: .utility) {
            var saved: [UUID: Int] = [:]
            for (id, clip) in clips {
                saved[id] = audio.save(clip, for: id)
            }
            await MainActor.run { [weak self] in
                guard let self else { return audio.delete(Array(saved.keys)) }
                guard let index = self.records.firstIndex(where: { $0.id == record.id }) else {
                    return audio.delete(Array(saved.keys))  // deleted meanwhile
                }
                for i in self.records[index].lines.indices {
                    if let bytes = saved[self.records[index].lines[i].id] {
                        self.records[index].lines[i].audioBytes = bytes
                    }
                }
                self.store.save(self.records)
            }
        }
    }

    private func transcriptChanged(_ lines: [CallManager.Line]) {
        guard current != nil else { return }
        current?.lines = lines.map { CallRecord.Line(role: $0.role, text: $0.text) }
    }
}
