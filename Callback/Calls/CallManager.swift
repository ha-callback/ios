// CallKit-based calls: iPhone, iPad and Vision Pro. The Mac uses MacCallManager.swift.
#if !os(macOS)
import AVFoundation
import CallKit
import Combine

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
    @Published private(set) var transcript: [Line] = []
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
    /// Why "Talk to Home Assistant" couldn't start a call, for an alert.
    @Published var callError: String?

    private let client: HomeAssistantClient
    private let settings: DeviceSettings
    private let log: DebugLogging
    private let provider: CXProvider
    private let controller = CXCallController()
    private var sessions: [UUID: CallSession] = [:]
    private var ringTimers: [UUID: Timer] = [:]

    init(client: HomeAssistantClient, settings: DeviceSettings, log: DebugLogging) {
        self.client = client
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
    }

    // MARK: Incoming calls (from PushKit)

    /// Must be called for every VoIP push, before the push completion handler,
    /// or iOS stops delivering VoIP pushes to the app.
    func reportIncomingCall(payload: [AnyHashable: Any], completion: @escaping () -> Void) {
        let callID = payload["call_id"] as? String ?? ""
        let caller = payload["caller"] as? String ?? "Home Assistant"
        let ringTimeout = (payload["ring_timeout"] as? NSNumber)?.doubleValue ?? 30
        log.log("callkit", "VoIP push: call \(callID.prefix(6)) from \(caller), ring \(Int(ringTimeout)) s, " +
            "active calls=\(sessions.count)")

        let uuid = UUID()
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: caller)
        update.localizedCallerName = caller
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
                    Task { [client = self.client] in await client.decline(callID: callID, reason: busy ? "busy" : "declined") }
                }
                return
            }
            let session = self.makeSession(uuid: uuid, callID: callID, caller: caller)
            self.sessions[uuid] = session
            self.ringTimers[uuid] = Timer.scheduledTimer(withTimeInterval: ringTimeout, repeats: false) { [weak self] _ in
                self?.missed(uuid)
            }
            // Connect while ringing so Home Assistant can stop the ringing
            // if another phone answers first.
            session.connect()
        }
    }

    private func makeSession(uuid: UUID, callID: String, caller: String) -> CallSession {
        let session = CallSession(uuid: uuid, callID: callID, caller: caller, client: client, log: log)
        session.onRemoteEnd = { [weak self] reason in
            self?.provider.reportCall(with: uuid, endedAt: Date(), reason: reason.callKit)
            self?.cleanUp(uuid)
        }
        session.onTranscript = { [weak self] role, text in
            self?.transcript.append(Line(role: role, text: text))
        }
        session.onCallInfo = { [weak self] info in
            self?.callInfo = info
        }
        return session
    }

    // MARK: Outgoing calls ("Talk to Home Assistant")

    /// Call Home Assistant: an open conversation with the phone's assistant.
    /// Uses a CallKit outgoing call, so the system call screen, speaker,
    /// mute and Bluetooth all work as for a phone call.
    func startCallToHomeAssistant() {
        guard sessions.isEmpty else { return }
        log.log("callkit", "Talk to Home Assistant: starting outgoing call")
        Task { @MainActor in
            let uuid = UUID()
            do {
                let callID = try await client.startCall()
                let session = makeSession(uuid: uuid, callID: callID, caller: "Home Assistant")
                session.onConnected = { [weak self] in
                    self?.provider.reportOutgoingCall(with: uuid, connectedAt: Date())
                }
                sessions[uuid] = session
                let handle = CXHandle(type: .generic, value: "Home Assistant")
                let action = CXStartCallAction(call: uuid, handle: handle)
                try await controller.request(CXTransaction(action: action))
            } catch {
                log.log("callkit", "outgoing call failed: \(error.localizedDescription)")
                sessions[uuid]?.hangUp()
                cleanUp(uuid)
                callError = "Couldn't call Home Assistant: \(error.localizedDescription)"
            }
        }
    }

    private func missed(_ uuid: UUID) {
        guard let session = sessions[uuid], !session.answered else { return }
        session.log("not answered in time (missed)")
        provider.reportCall(with: uuid, endedAt: Date(), reason: .unanswered)
        session.decline(reason: "missed")
        Task { await client.decline(callID: session.callID, reason: "missed") }
        cleanUp(uuid)
    }

    private func cleanUp(_ uuid: UUID) {
        ringTimers.removeValue(forKey: uuid)?.invalidate()
        sessions.removeValue(forKey: uuid)
        if sessions.isEmpty { activeCaller = nil }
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
        transcript = []
        callInfo = nil
        activeCaller = session.caller
        session.answer()
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard let session = sessions[action.callUUID] else {
            log.log("callkit", "start for unknown call; failing")
            return action.fail()
        }
        session.log("CallKit start (outgoing) action")
        transcript = []
        callInfo = nil
        activeCaller = session.caller
        let update = CXCallUpdate()
        update.remoteHandle = action.handle
        update.localizedCallerName = session.caller
        update.supportsHolding = false
        update.supportsDTMF = false
        provider.reportCall(with: action.callUUID, updated: update)
        session.answer()  // our side "answers" at once: connect and start audio
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        if let session = sessions[action.callUUID] {
            session.log("CallKit end action (answered=\(session.answered))")
            if session.answered {
                session.hangUp()
            } else {
                // Over the socket if connected, and over HTTP in case it isn't.
                session.decline()
                Task { await client.decline(callID: session.callID, reason: "declined") }
            }
        }
        cleanUp(action.callUUID)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        sessions[action.callUUID]?.log("muted=\(action.isMuted)")
        sessions[action.callUUID]?.muted = action.isMuted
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
    func showForPreview(caller: String?, transcript: [Line] = [], info: CallInfo? = nil) {
        activeCaller = caller
        self.transcript = transcript
        callInfo = info
    }
}
#endif
