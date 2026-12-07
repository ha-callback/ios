import Foundation

/// Why Home Assistant (or the network) ended a call. Platform-neutral so the
/// session works on macOS, which has no CallKit.
enum CallEndReason {
    case remoteEnded, failed, unanswered, answeredElsewhere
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
    let caller: String

    /// Home Assistant ended the call (or it failed). Report it to CallKit.
    var onRemoteEnd: ((CallEndReason) -> Void)?
    var onTranscript: ((_ role: String, _ text: String) -> Void)?
    /// Why Home Assistant placed the call and which assistant answers.
    var onCallInfo: ((CallInfo) -> Void)?
    /// Answered and connected: Home Assistant is about to speak.
    var onConnected: (() -> Void)?

    private(set) var answered = false
    var muted = false

    private let client: HomeAssistantClient
    private let debugLog: DebugLogging
    private let audio = CallAudio()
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

    init(uuid: UUID, callID: String, caller: String, client: HomeAssistantClient, log: DebugLogging) {
        self.uuid = uuid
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
            log("receiving clip \(id): rate=\(Int(rate)) channels=\(channels)")
        case "audio_end":
            guard let item = incoming, item.id == id else {
                log("clip \(id) ended without audio_start; skipping")
                return played(id)
            }
            incoming = nil
            log("clip \(id) received: \(item.bytes) bytes")
            guard let handle = item.handle else { return played(id) }
            audio.endStream(handle) { [weak self] in
                self?.log("clip \(id) played")
                self?.played(id)
            }
        case "tone":
            let tone = Tone(rawValue: msg["name"] as? String ?? "") ?? .preannounce
            log("tone \(tone.rawValue)")
            audio.play(tone: tone) { [weak self] in self?.played(id) }
        case "play_url":
            log("media to play: \(msg["url"] as? String ?? "")")
            playURL(msg["url"] as? String ?? "", id: id)
        case "listen":
            let tone = msg["tone"] as? Bool ?? true
            log("listening (tone=\(tone), microphone connected=\(audio.microphoneReady))")
            audio.microphoneNeeded()
            if tone { audio.play(tone: .listen) {} }
            listening = true
        case "stream_mic":
            let enabled = msg["enabled"] as? Bool ?? false
            log("stream microphone for the whole call: \(enabled)")
            if enabled { audio.microphoneNeeded() }
            streamMic = enabled
        case "stop_playback":
            log("Home Assistant heard you: stopping playback")
            incoming = nil
            audio.stopPlayback()
        case "stop_listening":
            let micBytes = listeningLock.withLock { _micBytesSent }
            log("stop listening (microphone bytes sent so far=\(micBytes))")
            listening = false
        case "transcript":
            log("transcript \(msg["role"] as? String ?? ""): \(msg["text"] as? String ?? "")")
            onTranscript?(msg["role"] as? String ?? "", msg["text"] as? String ?? "")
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
                    self?.played(id)
                }
            } catch {
                log("could not play \(path): \(error.localizedDescription)")
                played(id)
            }
        }
    }
}
