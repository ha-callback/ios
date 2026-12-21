// Native macOS calls. macOS has no CallKit or VoIP pushes, so Home Assistant
// (via the relay) sends a time-sensitive notification with Answer / Decline
// buttons, and the app shows its own call window.
#if os(macOS)
import AppKit
import Combine
import UserNotifications

final class CallManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    struct Line: Identifiable {
        let id = UUID()
        let role: String
        let text: String
    }

    enum Phase { case ringing, connecting, active }

    @Published private(set) var activeCaller: String?
    /// What the call in progress is about, e.g. "Question".
    @Published private(set) var activeSubject: String?
    /// This Mac placed the call in progress (set before activeCaller).
    private(set) var activeCallIsOutgoing = false
    @Published private(set) var phase: Phase?
    @Published private(set) var transcript: [Line] = []
    /// Audio for lines of `transcript`, by index, as it's paired up.
    @Published private(set) var lineAudio: [Int: RecordedAudio] = [:]
    /// Listening or speaking, for the call window.
    @Published private(set) var activity = CallActivity.idle
    /// Progress through what Home Assistant is reading out.
    @Published private(set) var speech: SpeechProgress?
    @Published private(set) var callInfo: CallInfo?
    /// When the call connected; nil while ringing or connecting.
    @Published private(set) var connectedAt: Date?
    @Published var muted = false {
        didSet { session?.muted = muted }
    }
    /// Why "Talk to Home Assistant" couldn't start a call, for an alert.
    @Published var callError: String?

    /// Opens the call window; set by a SwiftUI view that has `openWindow`.
    var openCallWindow: (() -> Void)?

    private static let category = "HA_CALLBACK"
    private static let answerAction = "ANSWER"
    private static let declineAction = "DECLINE"

    private let clients: HomeClients
    private let sessionStore: SessionStore
    private let log: DebugLogging
    private var session: CallSession?
    private var notificationID: String?
    private var ringTimer: Timer?
    private var ringtone: NSSound?

    init(clients: HomeClients, sessions: SessionStore, log: DebugLogging) {
        self.clients = clients
        self.sessionStore = sessions
        self.log = log
        super.init()
    }

    func registerCategories() {
        let answer = UNNotificationAction(identifier: Self.answerAction, title: "Answer", options: [.foreground])
        let decline = UNNotificationAction(identifier: Self.declineAction, title: "Decline", options: [.destructive])
        let category = UNNotificationCategory(
            identifier: Self.category, actions: [answer, decline],
            intentIdentifiers: [], options: [.customDismissAction]
        )
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories([category])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: Notifications

    /// Arrives while the app is running: ring in the app too.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        guard notification.request.content.categoryIdentifier == Self.category else {
            return completionHandler([.banner, .list])
        }
        DispatchQueue.main.async { self.incoming(notification) }
        completionHandler([.banner, .list])
    }

    /// The user clicked the notification or one of its buttons.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async {
            if response.notification.request.content.categoryIdentifier == Self.category {
                self.incoming(response.notification)
                switch response.actionIdentifier {
                case Self.answerAction: self.answer()
                case Self.declineAction, UNNotificationDismissActionIdentifier: self.decline()
                default: self.openCallWindow?()
                }
            }
            completionHandler()
        }
    }

    // MARK: Calls

    /// The call push arrived while the app is running, whichever app is in
    /// front (`willPresent` only runs while Callback is the active app).
    func incomingPush(_ info: [AnyHashable: Any]) {
        guard info["call_id"] != nil else { return }
        log.log("mac", "call push while running")
        ring(info: info, sentAt: Date(), notificationID: nil)
    }

    private func incoming(_ notification: UNNotification) {
        ring(
            info: notification.request.content.userInfo,
            sentAt: notification.date,
            notificationID: notification.request.identifier
        )
    }

    private func ring(info: [AnyHashable: Any], sentAt: Date, notificationID: String?) {
        guard let callID = info["call_id"] as? String, session?.callID != callID else { return }
        let caller = info["caller"] as? String ?? "Home Assistant"
        let subject = info["subject"] as? String
        let client = IncomingCallClient(
            homeID: info["home_id"] as? String, callID: callID,
            clients: clients, sessions: sessionStore, log: log
        )
        let ringTimeout = (info["ring_timeout"] as? NSNumber)?.doubleValue ?? 30
        // Notifications can be delivered late (e.g. the Mac was asleep).
        let remaining = ringTimeout - Date().timeIntervalSince(sentAt)
        log.log("mac", "call notification \(callID.prefix(6)) from \(caller), \(Int(remaining)) s left to answer")
        guard remaining > 0 else { return }
        if session != nil {
            Task { await client.decline(callID: callID, reason: "busy") }
            return
        }

        let session = makeSession(callID: callID, caller: caller, client: client)
        session.subject = subject
        self.session = session
        self.notificationID = notificationID
        callStarted(caller: caller, subject: subject, outgoing: false)
        phase = .ringing
        // Connect while ringing so Home Assistant can stop the ringing if
        // another device answers first.
        session.connect()
        startRingtone()
        ringTimer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
            self?.missed()
        }
        openCallWindow?()
        // Another app is usually in front: bounce the Dock icon until the
        // call is answered or ends, without taking the keyboard away.
        if !NSApp.isActive {
            NSApp.requestUserAttention(.criticalRequest)
        }
    }

    /// Call Home Assistant: an open conversation with this Mac's assistant.
    func startCallToHomeAssistant(_ home: Home) {
        guard session == nil else { return }
        let client = clients.client(for: home.id)
        Task { @MainActor in
            do {
                let callID = try await client.startCall()
                let session = makeSession(callID: callID, caller: home.title, client: client)
                self.session = session
                callStarted(caller: home.title, subject: nil, outgoing: true)
                phase = .connecting
                session.answer()
                session.audioDidActivate()
                openCallWindow?()
            } catch {
                callError = "Couldn't call \(home.title): \(error.localizedDescription)"
            }
        }
    }

    private func makeSession(callID: String, caller: String, client: HomeAssistantClient) -> CallSession {
        let session = CallSession(uuid: UUID(), callID: callID, caller: caller, client: client, log: log)
        session.onRemoteEnd = { [weak self] _ in self?.finish() }
        session.onTranscript = { [weak self] role, text in
            self?.transcript.append(Line(role: role, text: text))
        }
        session.onCallInfo = { [weak self, weak session] info in
            self?.callInfo = info
            // An older relay drops the subject from the push; show it now.
            if let session, session.subject == nil, let subject = info.subject {
                session.subject = subject
                self?.activeSubject = subject
            }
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
            self?.phase = .active
            self?.connectedAt = Date()
        }
        return session
    }

    /// Reset what the call window shows, for a new call.
    private func callStarted(caller: String, subject: String?, outgoing: Bool) {
        activeCallIsOutgoing = outgoing
        activeSubject = subject
        activeCaller = caller
        transcript = []
        lineAudio = [:]
        activity = .idle
        speech = nil
        callInfo = nil
        connectedAt = nil
        muted = false
    }

    // The call screen's controls, shared with iPhone (InCallView).
    func setMuted(_ muted: Bool) { self.muted = muted }
    /// A Mac has no earpiece to switch from.
    var canUseSpeaker: Bool { false }
    var speakerOn: Bool { false }
    func setSpeaker(_ on: Bool) {}

    func answer() {
        guard let session, phase == .ringing else { return }
        session.log("answered on the Mac")
        stopRinging()
        phase = .connecting
        session.answer()
        session.audioDidActivate()  // no audio session to wait for on macOS
        openCallWindow?()
        NSApp.activate()
    }

    func decline() {
        guard let session, phase == .ringing else { return }
        session.decline()
        Task { await session.client.decline(callID: session.callID, reason: "declined") }
        finish()
    }

    private func missed() {
        guard let session, phase == .ringing else { return }
        session.decline(reason: "missed")
        Task { await session.client.decline(callID: session.callID, reason: "missed") }
        finish()
    }

    /// Hang up (or decline, while ringing).
    func endActiveCall() {
        if phase == .ringing { return decline() }
        session?.hangUp()
        finish()
    }

    private func finish() {
        log.log("mac", "call finished")
        stopRinging()
        let center = UNUserNotificationCenter.current()
        if let notificationID {
            center.removeDeliveredNotifications(withIdentifiers: [notificationID])
        } else if let callID = session?.callID {
            // Rung from the push itself: find the call's notification.
            center.getDeliveredNotifications { delivered in
                let ids = delivered
                    .filter { $0.request.content.userInfo["call_id"] as? String == callID }
                    .map(\.request.identifier)
                center.removeDeliveredNotifications(withIdentifiers: ids)
            }
        }
        notificationID = nil
        session = nil
        phase = nil
        activeCaller = nil
        activeSubject = nil
        connectedAt = nil
        activity = .idle
        speech = nil
    }

    private func startRingtone() {
        ringtone = NSSound(named: NSSound.Name("Ping"))
        ringtone?.loops = true
        ringtone?.play()
    }

    private func stopRinging() {
        ringTimer?.invalidate()
        ringTimer = nil
        ringtone?.stop()
        ringtone = nil
    }
}
#endif

#if os(macOS)
extension CallManager {
    /// Show a call in SwiftUI previews, without notifications or Home Assistant.
    func showForPreview(caller: String?, subject: String? = nil, phase: Phase? = .active, transcript: [Line] = [], info: CallInfo? = nil,
                        connectedAt: Date? = nil, muted: Bool = false, speakerOn: Bool = false,
                        activity: CallActivity = .idle, speech: SpeechProgress? = nil) {
        activeCaller = caller
        activeSubject = subject
        self.phase = phase
        self.transcript = transcript
        callInfo = info
        self.connectedAt = connectedAt
        self.muted = muted
        self.activity = activity
        self.speech = speech
    }
}
#endif
