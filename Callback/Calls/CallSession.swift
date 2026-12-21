import Foundation

/// Why Home Assistant (or the network) ended a call. Platform-neutral so the
/// session works on macOS, which has no CallKit.
enum CallEndReason {
    case remoteEnded, failed, unanswered, answeredElsewhere
}

/// What the call is doing now, for the call screen.
enum CallActivity: Equatable {
    case idle
    /// The microphone is open for Home Assistant.
    case listening
    /// Playing what Home Assistant says (or media it sent).
    case speaking
}

/// How far Home Assistant's current clip has been read out, for a
/// progress bar under its line.
struct SpeechProgress: Equatable {
    /// The transcript line being read out, once it's known.
    var lineIndex: Int?
    /// When the clip started playing; nil until its first audio arrives.
    var startedAt: Date?
    /// Seconds of audio received so far: the clip's full length once `complete`.
    var seconds: Double
    var complete: Bool

    /// 0...1 at the given time. While the clip is still arriving its length
    /// isn't final, so this stops short of the end until it is.
    func fraction(at now: Date) -> Double {
        guard let startedAt, seconds > 0 else { return 0 }
        let value = now.timeIntervalSince(startedAt) / seconds
        return min(max(value, 0), complete ? 1 : 0.95)
    }
}

/// One call: the WebSocket to Home Assistant plus the audio engine.
/// See custom_components/callback/call.py for the protocol.
/// All methods except the capture callback run on the main queue.
///
/// The socket is opened as soon as the phone rings, so Home Assistant can
/// stop the ringing when the call is answered on another phone. If that
/// early connection fails or drops, answering connects again.
final class CallSession: NSObject, URLSessionWebSocketDelegate {
    let uuid: UUID
    let callID: String
    /// The home's name.
    let caller: String
    /// What the call is about (from the push, or Home Assistant's call info).
    var subject: String?

    /// Home Assistant ended the call (or it failed). Report it to CallKit.
    var onRemoteEnd: ((CallEndReason) -> Void)?
    var onTranscript: ((_ role: String, _ text: String) -> Void)?
    /// Why Home Assistant placed the call and which assistant answers.
    var onCallInfo: ((CallInfo) -> Void)?
    /// Answered and connected: Home Assistant is about to speak.
    var onConnected: (() -> Void)?
    /// The audio for a line of the transcript (its index in the order the
    /// lines arrived): Home Assistant's clip, or what the microphone heard.
    var onLineAudio: ((_ lineIndex: Int, RecordedAudio) -> Void)?
    /// Listening, speaking or neither; on the main queue.
    var onActivity: ((CallActivity) -> Void)?
    /// Progress through the clip being read out (nil when none); on the main queue.
    var onSpeech: ((SpeechProgress?) -> Void)?

    private(set) var answered = false
    var muted = false

    /// The home this call is with.
    let client: HomeAssistantClient
    private let debugLog: DebugLogging
    private let audio: CallAudioEngine
    private var urlSession: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var socketOpen = false
    private var connecting = false
    private var audioActive = false
    private var readySent = false
    private var finished = false

    // Clip currently arriving: Home Assistant's id, the player's handle
    // (nil if it's being skipped), and bytes received so far.
    private var incoming: (id: Int, handle: Int?, bytes: Int)?

    // Pairing audio with transcript lines, by role. Each clip Home Assistant
    // sends is one assistant line; each listening window is one user line.
    // Whichever comes first waits for the other. A listening window with no
    // transcript (nothing said) is dropped when the next one starts.
    private var incomingAudio: RecordedAudio?
    private var lineCount = 0
    private var lineWaitingForAudio: [String: Int] = [:]
    private var audioWaitingForLine: [String: RecordedAudio] = [:]
    private var heard = Data()  // microphone audio this listening window (guarded by listeningLock)
    // Loudest sample and bytes so far in the current 2 s of listening, for
    // the debug log (guarded by listeningLock).
    private var levelPeak: Int16 = 0
    private var levelBytes = 0
    /// Clips and media queued to play; speaking while above zero.
    private var playingCount = 0
    private var activity = CallActivity.idle

    // Clips queued to play, in order, for the progress bar. The first is
    // playing (clips play one after another); its start is when its audio
    // first arrived or when the clip before it finished.
    private struct Spoken {
        let id: Int
        let bytesPerSecond: Double
        var seconds = 0.0
        var complete = false
        var startedAt: Date?
        var lineIndex: Int?
    }
    private var spoken: [Spoken] = []
    /// The clip whose audio waits in audioWaitingForLine["assistant"].
    private var waitingClipID: Int?
    private var speech: SpeechProgress?  // microphone audio this listening window (guarded by listeningLock)

    private let listeningLock = NSLock()
    private var _listening = false
    private var _streamMic = false  // whole call, for barge-in (stream_mic)
    private var _micBytesSent = 0
    private var listening: Bool {
        get { listeningLock.withLock { _listening } }
        set { listeningLock.withLock { _listening = newValue } }
    }
    private var streamMic: Bool {
        get { listeningLock.withLock { _streamMic } }
        set { listeningLock.withLock { _streamMic = newValue } }
    }

    // Log lines written before the socket opened, forwarded once it does.
    private var pendingLogs: [String] = []

    init(uuid: UUID, callID: String, caller: String, client: HomeAssistantClient, log: DebugLogging,
         audio: CallAudioEngine = CallAudio()) {
        self.uuid = uuid
        self.audio = audio
        self.callID = callID
        self.caller = caller
        self.client = client
        self.debugLog = log
        super.init()
        audio.onCapture = { [weak self] data in
            guard let self, self.listening || self.streamMic, !self.muted else { return }
            let first = self.listeningLock.withLock {
                defer { self._micBytesSent += data.count }
                return self._micBytesSent == 0
            }
            if first { DispatchQueue.main.async { self.log("first microphone audio sent (\(data.count) bytes)") } }
            self.socket?.send(.data(data)) { _ in }
            if self.listening { self.heardWhileListening(data) }
        }
        audio.onLog = { [weak self] message in
            DispatchQueue.main.async { self?.log(message) }
        }
        self.log("call created (caller \(caller))")
    }

    /// Debug log: the app's log file and console, and Home Assistant (which
    /// keeps it with the call's details) once the socket is open.
    func log(_ message: String) {
        debugLog.log("call \(callID.prefix(6))", message)
        if socketOpen {
            send(["type": "log", "message": String(message.prefix(300))])
        } else {
            pendingLogs.append(message)
            if pendingLogs.count > 60 { pendingLogs.removeFirst() }
        }
    }

    // MARK: Lifecycle

    /// Open the socket (while ringing, or on answer if not connected yet).
    func connect() {
        guard !finished, socket == nil, !connecting else { return }
        connecting = true
        log("connecting to Home Assistant (answered=\(answered))")
        Task { @MainActor in
            defer { connecting = false }
            do {
                let request = try await client.callSocketRequest(callID: callID)
                guard !finished else { return }
                log("opening \(request.url?.host() ?? "?") call socket")
                let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
                urlSession = session
                let task = session.webSocketTask(with: request)
                task.maximumMessageSize = 4 * 1024 * 1024
                socket = task
                task.resume()
                receive()
            } catch {
                log("could not connect: \(error.localizedDescription)")
                if answered { end(.failed) }
            }
        }
    }

    /// The user tapped Answer.
    func answer() {
        log("answered (socket open=\(socketOpen))")
        answered = true
        CallAudio.configureSession()
        if socket == nil { connect() } else { sendReadyIfPossible() }
    }

    /// The user declined, or the phone stopped ringing unanswered ("missed").
    func decline(reason: String = "declined") {
        guard !finished else { return }
        log("declined: \(reason)")
        send(["type": "decline", "reason": reason])
        teardown()
    }

    /// CallKit activated the audio session.
    func audioDidActivate() {
        // Once per activation (the simulator activates it itself as well).
        guard !audioActive else { return }
        log("audio session activated")
        do {
            try audio.start()
            audioActive = true
            sendReadyIfPossible()
        } catch {
            log("audio failed to start: \(error)")
            end(.failed)
        }
    }

    func audioDidDeactivate() {
        log("audio session deactivated")
        audio.stop()
        audioActive = false
    }

    /// The user hung up on the phone.
    func hangUp() {
        guard !finished else { return }
        log("hung up on the phone")
        send(["type": "hangup"])
        teardown()
    }

    private func end(_ reason: CallEndReason) {
        guard !finished else { return }
        log("call ended: \(reason)")
        teardown()
        onRemoteEnd?(reason)
    }

    private func teardown() {
        let micBytes = listeningLock.withLock { _micBytesSent }
        debugLog.log("call \(callID.prefix(6))", "teardown, microphone bytes sent=\(micBytes)")
        finished = true
        listening = false
        playingCount = 0
        updateActivity()
        spoken = []
        updateSpeech()
        audio.stop()
        closeSocket()
    }

    private func closeSocket() {
        socket?.cancel(with: .normalClosure, reason: nil)
        urlSession?.finishTasksAndInvalidate()
        socket = nil
        urlSession = nil
        socketOpen = false
    }

    /// The socket closed or failed.
    private func socketLost() {
        guard !finished else { return }
        debugLog.log("call \(callID.prefix(6))", "socket lost (answered=\(answered), ready sent=\(readySent))")
        if answered {
            end(readySent ? .remoteEnded : .failed)
        } else {
            // Only the early connection was lost; answering reconnects.
            closeSocket()
        }
    }

    private func sendReadyIfPossible() {
        guard answered, socketOpen, audioActive, !readySent else {
            if !readySent {
                log("not ready yet: answered=\(answered) socket open=\(socketOpen) audio active=\(audioActive)")
            }
            return
        }
        readySent = true
        log("sending ready")
        send(["type": "ready"])
        onConnected?()
    }

    // MARK: WebSocket

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        guard webSocketTask === socket else { return }
        socketOpen = true
        for line in pendingLogs { send(["type": "log", "message": String(line.prefix(300))]) }
        pendingLogs.removeAll()
        log("socket open")
        if !answered { send(["type": "ringing"]) }
        sendReadyIfPossible()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === socket else { return }
        let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        debugLog.log("call \(callID.prefix(6))", "socket closed by server: code=\(closeCode.rawValue) \(text)")
        socketLost()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === socket, let error else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        debugLog.log("call \(callID.prefix(6))", "socket error: \(error.localizedDescription) (HTTP \(status.map(String.init) ?? "-"))")
        socketLost()
    }

    private func receive() {
        let task = socket
        task?.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, !self.finished, task === self.socket else { return }
                switch result {
                case .success(.string(let text)):
                    self.handle(text)
                    self.receive()
                case .success(.data(let data)):
                    // Play each piece as it arrives.
                    if let handle = self.incoming?.handle { self.audio.appendStream(handle, pcm: data) }
                    self.incoming?.bytes += data.count
                    self.incomingAudio?.pcm.append(data)
                    if let id = self.incoming?.id { self.received(data.count, clip: id) }
                    self.receive()
                case .success:
                    self.receive()
                case .failure(let error):
                    self.debugLog.log("call \(self.callID.prefix(6))", "receive failed: \(error.localizedDescription)")
                    self.socketLost()
                }
            }
        }
    }

    private func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message),
              let text = String(data: data, encoding: .utf8) else { return }
        socket?.send(.string(text)) { _ in }
    }

    private func played(_ id: Int) {
        send(["type": "played", "id": id])
    }

    private func handle(_ text: String) {
        guard let msg = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let type = msg["type"] as? String else { return }
        let id = msg["id"] as? Int ?? 0

        switch type {
        case "audio_start":
            let rate = (msg["rate"] as? NSNumber)?.doubleValue ?? 16000
            let channels = msg["channels"] as? Int ?? 1
            incoming = (id, audio.beginStream(rate: rate, channels: channels, label: "clip \(id)"), 0)
            incomingAudio = RecordedAudio(pcm: Data(), rate: rate, channels: channels)
            if incoming?.handle != nil {
                startedPlaying()
                spoken.append(Spoken(id: id, bytesPerSecond: rate * Double(2 * max(channels, 1))))
            }
            log("receiving clip \(id): rate=\(Int(rate)) channels=\(channels)")
        case "audio_end":
            guard let item = incoming, item.id == id else {
                log("clip \(id) ended without audio_start; skipping")
                return played(id)
            }
            incoming = nil
            log("clip \(id) received: \(item.bytes) bytes")
            clipFinished(id: id)
            if let i = spoken.firstIndex(where: { $0.id == id }) { spoken[i].complete = true }
            updateSpeech()
            guard let handle = item.handle else { return played(id) }
            audio.endStream(handle) { [weak self] in
                self?.log("clip \(id) played")
                self?.stoppedPlaying()
                self?.clipPlayed(id)
                self?.played(id)
            }
        case "tone":
            let tone = Tone(rawValue: msg["name"] as? String ?? "") ?? .preannounce
            log("tone \(tone.rawValue)")
            audio.play(tone: tone) { [weak self] in self?.played(id) }
        case "play_url":
            log("media to play: \(msg["url"] as? String ?? "")")
            startedPlaying()
            playURL(msg["url"] as? String ?? "", id: id)
        case "listen":
            let tone = msg["tone"] as? Bool ?? true
            log("listening (tone=\(tone), microphone connected=\(audio.microphoneReady))")
            audio.microphoneNeeded()
            if tone {
                audio.play(tone: .listen) {}
                audio.buzz()
            }
            listeningLock.withLock { heard = Data(); levelPeak = 0; levelBytes = 0 }
            audioWaitingForLine["user"] = nil
            listening = true
            updateActivity()
        case "stream_mic":
            let enabled = msg["enabled"] as? Bool ?? false
            log("stream microphone for the whole call: \(enabled)")
            if enabled { audio.microphoneNeeded() }
            streamMic = enabled
        case "stop_playback":
            log("Home Assistant heard you: stopping playback")
            let interrupted = incoming?.id
            incoming = nil
            clipFinished(id: interrupted)  // what arrived before the interruption
            audio.stopPlayback()
            playingCount = 0
            updateActivity()
            spoken = []
            updateSpeech()
        case "stop_listening":
            let micBytes = listeningLock.withLock { _micBytesSent }
            log("stop listening (microphone bytes sent so far=\(micBytes))")
            listening = false
            updateActivity()
            let pcm = listeningLock.withLock { () -> Data in
                defer { heard = Data() }
                return heard
            }
            if !pcm.isEmpty { audioReady(RecordedAudio(pcm: pcm, rate: 16000, channels: 1), role: "user") }
        case "transcript":
            log("transcript \(msg["role"] as? String ?? ""): \(FullLogging.shared.said(msg["text"] as? String ?? ""))")
            let role = msg["role"] as? String ?? ""
            onTranscript?(role, msg["text"] as? String ?? "")
            lineArrived(role: role)
        case "call_info":
            guard let info = CallInfo(message: msg) else { return }
            log("call info: \(info.trigger), assistant \(info.assistant?.name ?? "unknown")")
            onCallInfo?(info)
        case "hangup":
            log("Home Assistant hung up: \(msg["reason"] as? String ?? "")")
            listening = false
            end(answered ? .remoteEnded : .unanswered)
        case "cancel":
            // Answered on another phone, or Home Assistant gave up.
            log("Home Assistant cancelled the call: \(msg["reason"] as? String ?? "")")
            end(msg["reason"] as? String == "answered_elsewhere" ? .answeredElsewhere : .unanswered)
        default:
            log("unknown message: \(type)")
        }
    }

    /// Keep what the microphone heard (for "Save call audio") and log its
    /// level every 2 seconds, so a silent microphone shows in the debug log.
    /// On the audio thread.
    private func heardWhileListening(_ data: Data) {
        var peak: Int16 = 0
        data.withUnsafeBytes { raw in
            for sample in raw.bindMemory(to: Int16.self) {
                let level = sample == .min ? .max : abs(sample)
                if level > peak { peak = level }
            }
        }
        let report: Int16? = listeningLock.withLock {
            heard.append(data)
            levelPeak = max(levelPeak, peak)
            levelBytes += data.count
            guard levelBytes >= 64000 else { return nil }  // 2 s at 16 kHz, 16-bit
            defer { levelPeak = 0; levelBytes = 0 }
            return levelPeak
        }
        if let report {
            let percent = Int((Double(report) / Double(Int16.max) * 100).rounded())
            DispatchQueue.main.async {
                self.log("microphone level while listening: peak \(percent)%" + (percent == 0 ? " (silent)" : ""))
            }
        }
    }

    // MARK: Activity

    private func startedPlaying() {
        playingCount += 1
        updateActivity()
    }

    private func stoppedPlaying() {
        playingCount = max(0, playingCount - 1)
        updateActivity()
    }

    /// Speaking wins: with barge-in the microphone is open while Home
    /// Assistant talks.
    private func updateActivity() {
        let now: CallActivity = playingCount > 0 ? .speaking : (listening ? .listening : .idle)
        guard now != activity else { return }
        activity = now
        onActivity?(now)
    }

    // MARK: Audio for each line

    private func clipFinished(id: Int?) {
        guard let clip = incomingAudio else { return }
        incomingAudio = nil
        if !clip.pcm.isEmpty { audioReady(clip, role: "assistant", clipID: id) }
    }

    private func audioReady(_ clip: RecordedAudio, role: String, clipID: Int? = nil) {
        if let index = lineWaitingForAudio.removeValue(forKey: role) {
            onLineAudio?(index, clip)
            setLine(index, forClip: clipID)
        } else {
            audioWaitingForLine[role] = clip
            if role == "assistant" { waitingClipID = clipID }
        }
    }

    private func lineArrived(role: String) {
        let index = lineCount
        lineCount += 1
        if let clip = audioWaitingForLine.removeValue(forKey: role) {
            onLineAudio?(index, clip)
            if role == "assistant" {
                setLine(index, forClip: waitingClipID)
                waitingClipID = nil
            }
        } else {
            lineWaitingForAudio[role] = index
        }
        updateSpeech()
    }

    // MARK: Read-out progress

    private func received(_ bytes: Int, clip id: Int) {
        guard let i = spoken.firstIndex(where: { $0.id == id }) else { return }
        spoken[i].seconds += Double(bytes) / spoken[i].bytesPerSecond
        if i == 0 && spoken[i].startedAt == nil { spoken[i].startedAt = Date() }
        updateSpeech()
    }

    private func clipPlayed(_ id: Int) {
        spoken.removeAll { $0.id == id }
        if !spoken.isEmpty, spoken[0].startedAt == nil, spoken[0].seconds > 0 { spoken[0].startedAt = Date() }
        updateSpeech()
    }

    private func setLine(_ index: Int, forClip id: Int?) {
        guard let id, let i = spoken.firstIndex(where: { $0.id == id }) else { return }
        spoken[i].lineIndex = index
        updateSpeech()
    }

    private func updateSpeech() {
        var now: SpeechProgress?
        if let head = spoken.first {
            // A line that arrived while its clip is still coming is that clip's.
            let line = head.lineIndex ?? (head.id == incoming?.id ? lineWaitingForAudio["assistant"] : nil)
            now = SpeechProgress(lineIndex: line, startedAt: head.startedAt, seconds: head.seconds,
                                 complete: head.complete)
        }
        guard now != speech else { return }
        speech = now
        onSpeech?(now)
    }

    private func playURL(_ path: String, id: Int) {
        Task { @MainActor in
            do {
                let (url, token) = try await client.resolve(path)
                var req = URLRequest(url: url)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                let (tmp, _) = try await URLSession.shared.download(for: req)
                let file = tmp.deletingPathExtension().appendingPathExtension(url.pathExtension)
                try? FileManager.default.moveItem(at: tmp, to: file)
                audio.play(file: file) { [weak self] in
                    try? FileManager.default.removeItem(at: file)
                    self?.stoppedPlaying()
                    self?.played(id)
                }
            } catch {
                log("could not play \(path): \(error.localizedDescription)")
                stoppedPlaying()
                played(id)
            }
        }
    }
}
