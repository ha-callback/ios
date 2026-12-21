import Foundation

// In-memory stand-ins for the app's services, for SwiftUI previews (see
// DependencyContainer.forPreview) and unit tests.

extension HASession {
    static let preview = HASession(
        baseURL: URL(string: "http://homeassistant.local:8123")!,
        clientID: "http://homeassistant.local:8123/",
        accessToken: "preview-access-token",
        refreshToken: "preview-refresh-token",
        expiresAt: .distantFuture
    )
}

final class InMemoryDebugLog: DebugLogging, @unchecked Sendable {
    static let sampleLines = [
        "2026-12-07 09:41:00.000 [app] registration: Ready to receive calls",
        "2026-12-07 09:41:05.120 [callkit] VoIP push: call 3fa1c2 from Home Assistant, ring 30 s, active calls=0",
        "2026-12-07 09:41:07.480 [call 3fa1c2] answered (socket open=true)",
        "2026-12-07 09:41:12.900 [call 3fa1c2] Home Assistant hung up: done",
    ]

    private let lock = NSLock()
    private var lines: [String]

    init(lines: [String] = []) {
        self.lines = lines
    }

    func log(_ category: String, _ message: String) {
        lock.withLock { lines.append("[\(category)] \(message)") }
    }

    var entries: [String] { lock.withLock { lines } }

    func clear() {
        lock.withLock { lines = [] }
    }

    func export(header: [String: String]) -> String {
        (header.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" } + [""] + entries)
            .joined(separator: "\n")
    }
}

actor InMemorySessionStore: SessionStore {
    private var list: [Home]

    init(homes: [Home] = []) {
        list = homes
    }

    var homes: [Home] { list }

    @discardableResult
    func add(_ session: HASession, deviceName: String) -> Home {
        if let index = list.firstIndex(where: { $0.session.baseURL == session.baseURL }) {
            list[index].session = session
            return list[index]
        }
        let home = Home(id: UUID().uuidString, session: session, deviceName: deviceName)
        list.append(home)
        return home
    }

    func update(_ home: Home) {
        if let index = list.firstIndex(where: { $0.id == home.id }) { list[index] = home }
    }

    func remove(_ id: String) {
        list.removeAll { $0.id == id }
    }

    func validSession(for id: String) throws -> HASession {
        guard let home = list.first(where: { $0.id == id }) else { throw AuthError.signedOut }
        return home.session
    }
}

extension Home {
    static let preview = Home(
        id: "preview-home", session: .preview, homeID: "preview-instance", name: "Sunny Villa",
        deviceName: "Preview iPhone", entityID: "assist_satellite.preview_iphone", userName: "Alex"
    )

    static let previewBeach: Home = {
        var session = HASession.preview
        session.baseURL = URL(string: "https://beach.example.com")!
        return Home(
            id: "preview-beach", session: session, homeID: "beach-instance", name: "Beach House",
            deviceName: "Preview iPhone", entityID: "assist_satellite.preview_iphone_2", userName: "Alex"
        )
    }()
}

/// Signs in to every server, with `session` (or one for that server).
struct StubLoginService: LoginService {
    var session: HASession?
    /// Act like a Home Assistant that only answers over http.
    var httpOnly = false

    func checkServer(baseURL: URL) async throws {
        if httpOnly && baseURL.scheme == "https" { throw URLError(.secureConnectionFailed) }
    }

    func exchange(code: String, verifier: String, baseURL: URL) async throws -> HASession {
        session ?? Self.session(for: baseURL)
    }

    func refresh(_ s: HASession) async throws -> HASession { s }

    func revoke(_ s: HASession) async {}

    private static func session(for baseURL: URL) -> HASession {
        var session = HASession.preview
        session.baseURL = baseURL
        session.clientID = LoginAPI.clientID(for: baseURL)
        return session
    }
}

/// Accepts every request; calls can't connect (there's no server).
struct StubHomeAssistantClient: HomeAssistantClient {
    var registrationFails = false
    /// The local id of the home this client is for.
    var home = Home.preview.id

    func register(voipToken: String?) async throws -> DeviceRegistration {
        if registrationFails { throw URLError(.notConnectedToInternet) }
        let known = [Home.preview, Home.previewBeach].first { $0.id == home }
        return DeviceRegistration(
            relayURL: URL(string: "https://callback-relay.clouddotdot.com"),
            entityID: known?.entityID ?? "assist_satellite.preview_iphone",
            homeID: known?.homeID ?? "instance-\(home)",
            homeName: known?.name, userName: "Alex"
        )
    }

    func update(name: String?, entityID: String?) async throws -> DeviceUpdate {
        DeviceUpdate(name: name ?? "Preview iPhone", entityID: entityID ?? "assist_satellite.preview_iphone")
    }

    func unregister() async {}

    func startCall() async throws -> String { "preview-call" }

    func scheduleTestCall(delay: Int) async throws {}

    func decline(callID: String, reason: String) async {}

    func callSocketRequest(callID: String) async throws -> URLRequest {
        throw URLError(.cannotConnectToHost)
    }

    func resolve(_ path: String) async throws -> (URL, String) {
        throw URLError(.cannotConnectToHost)
    }

    func hasCall(_ callID: String) async -> Bool { false }
}

struct StubHomeClients: HomeClients {
    var registrationFails = false

    func client(for homeID: String) -> HomeAssistantClient {
        StubHomeAssistantClient(registrationFails: registrationFails, home: homeID)
    }
}

final class InMemoryDeviceSettings: DeviceSettings, @unchecked Sendable {
    var deviceName: String
    var showsCallsInRecents = true
    var savesCallAudio = true

    init(deviceName: String) {
        self.deviceName = deviceName
    }
}

struct FixedNotificationPermission: NotificationPermission {
    var allowed: Bool

    func isAllowed() async -> Bool { allowed }
}

struct FixedMicrophonePermission: MicrophonePermission {
    var isGranted: Bool
    var wasRefused = false

    func request() async -> Bool { isGranted }
}

final class StubPushTokenProvider: PushTokenProvider {
    var token: String? {
        didSet { onTokenChange?(token) }
    }
    var onTokenChange: ((String?) -> Void)?

    init(token: String?) {
        self.token = token
    }
}

final class InMemoryCallHistoryStore: CallHistoryStore, @unchecked Sendable {
    private let lock = NSLock()
    private var records: [CallRecord]

    init(records: [CallRecord] = []) {
        self.records = records
    }

    func load() -> [CallRecord] { lock.withLock { records } }

    func save(_ records: [CallRecord]) {
        lock.withLock { self.records = records }
    }
}

/// Keeps audio in memory. A line it has nothing for (the preview history's)
/// plays a short made-up clip.
final class InMemoryCallAudioStore: CallAudioStore, @unchecked Sendable {
    private let lock = NSLock()
    private var clips: [UUID: Data] = [:]

    func save(_ audio: RecordedAudio, for lineID: UUID) -> Int? {
        guard let m4a = AudioClipEncoder.m4a(audio) else { return nil }
        lock.withLock { clips[lineID] = m4a }
        return m4a.count
    }

    func load(_ lineID: UUID) -> Data? {
        lock.withLock { clips[lineID] } ?? Self.sample
    }

    func delete(_ lineIDs: [UUID]) {
        lock.withLock { for id in lineIDs { clips[id] = nil } }
    }

    func deleteAll() {
        lock.withLock { clips = [:] }
    }

    private static let sample: Data? = {
        // About 4 seconds, long enough to see the progress bar move.
        let phrase = Tone.preannounce.samples(rate: 16000) + Tone.listen.samples(rate: 16000)
        let samples = Array(repeating: phrase, count: 6).flatMap { $0 }
        var pcm = Data()
        for sample in samples {
            withUnsafeBytes(of: Int16(sample * Float(Int16.max)).littleEndian) { pcm.append(contentsOf: $0) }
        }
        return AudioClipEncoder.m4a(RecordedAudio(pcm: pcm, rate: 16000, channels: 1))
    }()
}

extension CallRecord {
    static let previewHistory: [CallRecord] = {
        let now = Date()
        func record(
            _ minutesAgo: Double, seconds: Double, caller: String, trigger: String, _ lines: [(String, String)]
        ) -> CallRecord {
            let start = now.addingTimeInterval(-minutesAgo * 60)
            return CallRecord(
                id: UUID(), caller: caller, startedAt: start, endedAt: start.addingTimeInterval(seconds),
                lines: lines.map { Line(role: $0.0, text: $0.1, audioBytes: minutesAgo < 60 ? $0.1.count * 900 : nil) },
                info: CallInfo(trigger: trigger, assistant: .preview)
            )
        }
        return [
            record(12, seconds: 41, caller: "Home Assistant", trigger: "callback.ask_question", [
                ("assistant", "Nobody is home and the air conditioning is on. Should I turn it off?"),
                ("user", "Yes please."),
                ("assistant", "Turned off the air conditioning."),
            ]),
            record(60 * 5, seconds: 18, caller: "Home Assistant", trigger: "app", [
                ("user", "How many lights are on?"),
                ("assistant", "There are 3 lights on: kitchen, hallway and porch."),
            ]),
            record(60 * 26, seconds: 9, caller: "Front door", trigger: "callback.start_conversation", [
                ("assistant", "Someone is at the front door. Do you want me to unlock it?"),
                ("user", "No, leave it locked."),
                ("assistant", "OK, the front door stays locked."),
            ]),
        ]
    }()
}

extension CallInfo.Assistant {
    static let preview = CallInfo.Assistant(
        name: "Home Assistant Cloud", language: "en",
        conversationAgent: "OpenAI Conversation", speechToText: "Home Assistant Cloud",
        textToSpeech: "Home Assistant Cloud"
    )
}

/// Never reports a reconnect.
final class StubNetworkMonitor: NetworkMonitor {
    var onReconnect: (() -> Void)?
}
