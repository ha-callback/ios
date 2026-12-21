// CallKit-based calls: iPhone, iPad and Vision Pro. The Mac uses MacCallManager.swift.
#if !os(macOS)
import AVFoundation
import CallKit
import Combine
#if os(iOS)
import UIKit
#endif

private extension CallEndReason {
    var callKit: CXCallEndedReason {
        switch self {
        case .remoteEnded: return .remoteEnded
        case .failed: return .failed
        case .unanswered: return .unanswered
        case .answeredElsewhere: return .answeredElsewhere
        }
    }
}

/// Bridges VoIP pushes, CallKit and call sessions.
final class CallManager: NSObject, ObservableObject, CXProviderDelegate {
    struct Line: Identifiable {
        let id = UUID()
        let role: String
        let text: String
    }

    @Published private(set) var activeCaller: String?
    /// What the call in progress is about, e.g. "Question".
    @Published private(set) var activeSubject: String?
    /// This phone placed the call in progress (set before activeCaller).
    private(set) var activeCallIsOutgoing = false
    @Published private(set) var transcript: [Line] = []
    /// Audio for lines of `transcript`, by index, as it's paired up.
    @Published private(set) var lineAudio: [Int: RecordedAudio] = [:]
    /// Listening or speaking, for the call screen.
    @Published private(set) var activity = CallActivity.idle
    /// Progress through what Home Assistant is reading out.
    @Published private(set) var speech: SpeechProgress?
    /// Calls with Home Assistant show in the Phone app's Recents (a setting).
    @Published var showsCallsInRecents: Bool {
        didSet {
            settings.showsCallsInRecents = showsCallsInRecents
            let config = provider.configuration
            config.includesCallsInRecents = showsCallsInRecents
            provider.configuration = config
        }
    }
    @Published private(set) var callInfo: CallInfo?
    /// When the call connected (Home Assistant is listening); nil while connecting.
    @Published private(set) var connectedAt: Date?
    /// Mirrors CallKit's mute, which the system call screen can change too.
    @Published private(set) var muted = false
    /// Audio is coming out of the built-in loudspeaker.
    @Published private(set) var speakerOn = false
    /// Why "Talk to Home Assistant" couldn't start a call, for an alert.
    @Published var callError: String?

    private let clients: HomeClients
    private let sessionStore: SessionStore
    private let settings: DeviceSettings
    private let log: DebugLogging
    private let provider: CXProvider
    private let controller = CXCallController()
    private var sessions: [UUID: CallSession] = [:]
    private var ringTimers: [UUID: Timer] = [:]
    /// The speaker the person asked for; applied once the audio session is active.
    private var speakerWanted = false
    private var routeObserver: NSObjectProtocol?

    init(clients: HomeClients, sessions: SessionStore, settings: DeviceSettings, log: DebugLogging) {
        self.clients = clients
        self.sessionStore = sessions
        self.settings = settings
        self.log = log
        showsCallsInRecents = settings.showsCallsInRecents
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.generic]
        config.includesCallsInRecents = settings.showsCallsInRecents
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: nil)  // main queue
        #if os(iOS)
        // The route also changes from the system call screen, Control Centre
        // or when headphones connect.
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateSpeakerOn()
        }
        #endif
    }

    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    }

    // MARK: Incoming calls (from PushKit)

    /// Must be called for every VoIP push, before the push completion handler,
    /// or iOS stops delivering VoIP pushes to the app.
    func reportIncomingCall(payload: [AnyHashable: Any], completion: @escaping () -> Void) {
        let callID = payload["call_id"] as? String ?? ""
        let caller = payload["caller"] as? String ?? "Home Assistant"
        let subject = payload["subject"] as? String
        let homeID = payload["home_id"] as? String
        let ringTimeout = (payload["ring_timeout"] as? NSNumber)?.doubleValue ?? 30
        log.log("callkit", "VoIP push: call \(callID.prefix(6)) from \(caller), ring \(Int(ringTimeout)) s, " +
            "home \(homeID?.prefix(6) ?? "not named"), active calls=\(sessions.count)")
        // Which home is calling is worked out while it rings.
        let client = IncomingCallClient(
            homeID: homeID, callID: callID, clients: clients, sessions: sessionStore, log: log
        )

        let uuid = UUID()
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: caller)
        update.localizedCallerName = CallDisplay.name(caller: caller, subject: subject)
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false

        let busy = !sessions.isEmpty
        provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
            defer { completion() }
            guard let self else { return }
            log.log("callkit", "reported incoming call \(callID.prefix(6)): " +
                (error.map { "error \($0.localizedDescription)" } ?? "ok") + (busy ? ", busy" : ""))
            if error != nil || busy || callID.isEmpty {
                // Reported (as iOS requires) but we can't take it.
                if error == nil {
                    self.provider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
                }
                if !callID.isEmpty {
                    Task { await client.decline(callID: callID, reason: busy ? "busy" : "declined") }
                }
                return
            }
            let session = self.makeSession(uuid: uuid, callID: callID, caller: caller, client: client)
            session.subject = subject
            self.sessions[uuid] = session
            self.ringTimers[uuid] = Timer.scheduledTimer(withTimeInterval: ringTimeout, repeats: false) { [weak self] _ in
                self?.missed(uuid)
            }
            // Connect while ringing so Home Assistant can stop the ringing
            // if another phone answers first.
            session.connect()
        }
    }

    private func makeSession(uuid: UUID, callID: String, caller: String, client: HomeAssistantClient) -> CallSession {
        let session = CallSession(uuid: uuid, callID: callID, caller: caller, client: client, log: log)
        session.onRemoteEnd = { [weak self] reason in
            self?.provider.reportCall(with: uuid, endedAt: Date(), reason: reason.callKit)
            self?.cleanUp(uuid)
        }
        session.onTranscript = { [weak self] role, text in
            self?.transcript.append(Line(role: role, text: text))
        }
        session.onCallInfo = { [weak self, weak session] info in
            self?.callInfo = info
            // An older relay drops the subject from the push; show it now.
            guard let self, let session, session.subject == nil, let subject = info.subject else { return }
            session.subject = subject
            if activeCaller != nil { activeSubject = subject }
            let update = CXCallUpdate()
            update.localizedCallerName = CallDisplay.name(caller: session.caller, subject: subject)
            provider.reportCall(with: uuid, updated: update)
        }
        session.onLineAudio = { [weak self] index, audio in
            self?.lineAudio[index] = audio
        }
        session.onActivity = { [weak self] activity in
            self?.activity = activity
        }
        session.onSpeech = { [weak self] speech in
            self?.speech = speech
        }
        session.onConnected = { [weak self] in
            self?.connectedAt = Date()
        }
        return session
    }

    // MARK: Outgoing calls ("Talk to Home Assistant")

    /// Call Home Assistant: an open conversation with the phone's assistant.
    /// Uses a CallKit outgoing call, so the system call screen, speaker,
    /// mute and Bluetooth all work as for a phone call.
    func startCallToHomeAssistant(_ home: Home) {
        guard sessions.isEmpty else { return }
        log.log("callkit", "Talk to Home Assistant: starting outgoing call to \(home.session.baseURL.host() ?? "?")")
        let client = clients.client(for: home.id)
        Task { @MainActor in
            let uuid = UUID()
            do {
                let callID = try await client.startCall()
                let session = makeSession(uuid: uuid, callID: callID, caller: home.title, client: client)
                session.onConnected = { [weak self] in
                    self?.connectedAt = Date()
                    self?.provider.reportOutgoingCall(with: uuid, connectedAt: Date())
                }
                sessions[uuid] = session
                let handle = CXHandle(type: .generic, value: home.title)
                let action = CXStartCallAction(call: uuid, handle: handle)
                try await controller.request(CXTransaction(action: action))
            } catch {
                log.log("callkit", "outgoing call failed: \(error.localizedDescription)")
                sessions[uuid]?.hangUp()
                cleanUp(uuid)
                callError = "Couldn't call \(home.title): \(error.localizedDescription)"
            }
        }
    }

    private func missed(_ uuid: UUID) {
        guard let session = sessions[uuid], !session.answered else { return }
        session.log("not answered in time (missed)")
        provider.reportCall(with: uuid, endedAt: Date(), reason: .unanswered)
        session.decline(reason: "missed")
        Task { await session.client.decline(callID: session.callID, reason: "missed") }
        cleanUp(uuid)
    }

    private func cleanUp(_ uuid: UUID) {
        ringTimers.removeValue(forKey: uuid)?.invalidate()
        sessions.removeValue(forKey: uuid)
        if sessions.isEmpty {
            activeCaller = nil
            activeSubject = nil
            activity = .idle
            speech = nil
            connectedAt = nil
            muted = false
            speakerWanted = false
        }
    }

    /// Reset what the call screen shows, as a call is taken.
    private func callStarted(_ session: CallSession, outgoing: Bool) {
        transcript = []
        lineAudio = [:]
        activity = .idle
        speech = nil
        callInfo = nil
        connectedAt = nil
        muted = false
        speakerWanted = false
        activeCallIsOutgoing = outgoing
        activeSubject = session.subject
        activeCaller = session.caller
    }

    /// Mute or unmute through CallKit, so the system call screen agrees.
    func setMuted(_ muted: Bool) {
        for uuid in sessions.keys {
            controller.request(CXTransaction(action: CXSetMutedCallAction(call: uuid, muted: muted))) { [weak self] error in
                if let error { self?.log.log("callkit", "mute failed: \(error.localizedDescription)") }
            }
        }
    }

    /// Only an iPhone has a separate earpiece to switch away from.
    var canUseSpeaker: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone
        #else
        return false
        #endif
    }

    /// Play the call through the loudspeaker, or back through the earpiece.
    func setSpeaker(_ on: Bool) {
        speakerWanted = on
        applySpeaker()
    }

    private func applySpeaker() {
        #if os(iOS)
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.overrideOutputAudioPort(speakerWanted ? .speaker : .none)
            log.log("audio", "speaker \(speakerWanted ? "on" : "off"): \(CallAudio.routeDescription())")
        } catch {
            log.log("audio", "speaker \(speakerWanted ? "on" : "off") failed: \(error.localizedDescription)")
        }
        updateSpeakerOn()
        #endif
    }

    private func updateSpeakerOn() {
        #if os(iOS)
        speakerOn = activeCaller != nil && AVAudioSession.sharedInstance().currentRoute.outputs
            .contains { $0.portType == .builtInSpeaker }
        #endif
    }

    /// Hang up from the app's UI.
    func endActiveCall() {
        for uuid in sessions.keys {
            controller.request(CXTransaction(action: CXEndCallAction(call: uuid))) { _ in }
        }
    }

    // MARK: CXProviderDelegate

    func providerDidBegin(_ provider: CXProvider) {
        log.log("callkit", "provider ready")
    }

    func providerDidReset(_ provider: CXProvider) {
        log.log("callkit", "provider reset: ending \(sessions.count) call(s)")
        for session in sessions.values { session.hangUp() }
        for uuid in Array(sessions.keys) { cleanUp(uuid) }
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        guard let session = sessions[action.callUUID] else {
            log.log("callkit", "answer for unknown call; failing")
            return action.fail()
        }
        session.log("CallKit answer action")
        ringTimers.removeValue(forKey: action.callUUID)?.invalidate()
        callStarted(session, outgoing: false)
        session.answer()
        action.fulfill()
        activateAudioInSimulator(provider)
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard let session = sessions[action.callUUID] else {
            log.log("callkit", "start for unknown call; failing")
            return action.fail()
        }
        session.log("CallKit start (outgoing) action")
        callStarted(session, outgoing: true)
        let update = CXCallUpdate()
        update.remoteHandle = action.handle
        update.localizedCallerName = session.caller
        update.supportsHolding = false
        update.supportsDTMF = false
        provider.reportCall(with: action.callUUID, updated: update)
        session.answer()  // our side "answers" at once: connect and start audio
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
        action.fulfill()
        activateAudioInSimulator(provider)
    }

    /// The simulator's CallKit never activates the audio session (no
    /// `didActivate`), so a call there waits for audio forever. In the
    /// simulator only, turn the audio on ourselves; devices are unchanged.
    private func activateAudioInSimulator(_ provider: CXProvider) {
        #if targetEnvironment(simulator)
        DispatchQueue.main.async {
            let audioSession = AVAudioSession.sharedInstance()
            do {
                try audioSession.setActive(true)
            } catch {
                self.log.log("callkit", "simulator: audio session failed to start: \(error)")
                return
            }
            self.log.log("callkit", "simulator: CallKit doesn't activate audio here; activating it ourselves")
            self.provider(provider, didActivate: audioSession)
        }
        #endif
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        if let session = sessions[action.callUUID] {
            session.log("CallKit end action (answered=\(session.answered))")
            if session.answered {
                session.hangUp()
            } else {
                // Over the socket if connected, and over HTTP in case it isn't.
                session.decline()
                Task { await session.client.decline(callID: session.callID, reason: "declined") }
            }
        }
        cleanUp(action.callUUID)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        sessions[action.callUUID]?.log("muted=\(action.isMuted)")
        sessions[action.callUUID]?.muted = action.isMuted
        muted = action.isMuted
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        action.fail()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        let session = sessions.values.first { $0.answered }
        log.log("callkit", "audio session activated (call \(session.map { String($0.callID.prefix(6)) } ?? "none")); " +
            CallAudio.routeDescription())
        session?.audioDidActivate()
        // A speaker chosen while connecting takes effect now.
        if speakerWanted { applySpeaker() } else { updateSpeakerOn() }
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        log.log("callkit", "audio session deactivated")
        for session in sessions.values { session.audioDidDeactivate() }
    }

    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        log.log("callkit", "timed out performing \(type(of: action))")
        action.fulfill()
    }
}
#endif

#if !os(macOS)
extension CallManager {
    /// Show a call in SwiftUI previews, without CallKit or Home Assistant.
    func showForPreview(caller: String?, subject: String? = nil, transcript: [Line] = [], info: CallInfo? = nil,
                        connectedAt: Date? = nil, muted: Bool = false, speakerOn: Bool = false,
                        activity: CallActivity = .idle, speech: SpeechProgress? = nil) {
        activeCaller = caller
        activeSubject = subject
        self.activity = activity
        self.speech = speech
        self.transcript = transcript
        callInfo = info
        self.connectedAt = connectedAt
        self.muted = muted
        self.speakerOn = speakerOn
    }
}
#endif
