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
    }

    let id: UUID
    let caller: String
    let startedAt: Date
    var endedAt: Date?
    var lines: [Line]
    /// Why the call was placed and which assistant answered; nil for calls
    /// before Home Assistant sent it.
    var info: CallInfo?

    var duration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }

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

    init(trigger: String, assistant: Assistant? = nil) {
        self.trigger = trigger
        self.assistant = assistant
    }

    init?(message: [String: Any]) {
        guard let trigger = message["trigger"] as? String else { return nil }
        self.trigger = trigger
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
/// call manager, and keeps the most recent ones.
@MainActor
final class CallHistory: ObservableObject {
    /// Finished calls, newest first.
    @Published private(set) var records: [CallRecord]
    /// The call in progress, if any.
    @Published private(set) var current: CallRecord?

    static let limit = 100

    private let store: CallHistoryStore
    private let now: () -> Date
    private var subscriptions: Set<AnyCancellable> = []

    init(calls: CallManager, store: CallHistoryStore, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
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
    }

    convenience init(_ resolver: DependencyContainer) {
        self.init(calls: resolver.resolveRequired(), store: resolver.resolveRequired())
    }

    /// A finished call, or the one in progress.
    func record(id: CallRecord.ID) -> CallRecord? {
        current?.id == id ? current : records.first { $0.id == id }
    }

    func delete(at offsets: IndexSet) {
        records.remove(atOffsets: offsets)
        store.save(records)
    }

    func clear() {
        records = []
        store.save(records)
    }

    private func callerChanged(_ caller: String?) {
        if let caller {
            guard current == nil else { return }
            current = CallRecord(id: UUID(), caller: caller, startedAt: now(), lines: [])
        } else if var finished = current {
            current = nil
            // Nothing to look back on if they didn't say anything.
            guard finished.userSpoke else { return }
            finished.endedAt = now()
            records.insert(finished, at: 0)
            if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
            store.save(records)
        }
    }

    private func transcriptChanged(_ lines: [CallManager.Line]) {
        guard current != nil else { return }
        current?.lines = lines.map { CallRecord.Line(role: $0.role, text: $0.text) }
    }
}
