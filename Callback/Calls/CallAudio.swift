import AVFoundation
#if os(iOS)
import UIKit
#endif

/// What a call needs from its audio: the real `CallAudio`, or a fake in
/// tests (the real one needs a sound device).
protocol CallAudioEngine: AnyObject {
    /// Called on the audio thread with 16 kHz mono Int16 PCM.
    var onCapture: ((Data) -> Void)? { get set }
    /// Debug log lines (any thread).
    var onLog: ((String) -> Void)? { get set }
    var microphoneReady: Bool { get }
    func microphoneNeeded()
    func start() throws
    func stop()
    func beginStream(rate: Double, channels: Int, label: String) -> Int?
    func appendStream(_ handle: Int, pcm: Data)
    func endStream(_ handle: Int, completion: @escaping () -> Void)
    func play(pcm: Data, rate: Double, channels: Int, completion: @escaping () -> Void)
    func play(file url: URL, completion: @escaping () -> Void)
    func play(tone: Tone, completion: @escaping () -> Void)
    func buzz()
    func stopPlayback()
}

/// Microphone capture and speaker playback for one call.
///
/// Capture runs through Apple's voice processing (echo cancellation, noise
/// suppression) and is converted to what Home Assistant's speech-to-text
/// expects: 16 kHz, 16-bit, mono PCM. Playback accepts PCM at any rate.
final class CallAudio: CallAudioEngine {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private let sendFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private var captureConverter: AVAudioConverter?
    private(set) var running = false
    private var prepared = false

    /// Called on the audio thread with 16 kHz mono Int16 PCM.
    var onCapture: ((Data) -> Void)?
    /// Debug log lines (any thread).
    var onLog: ((String) -> Void)?
    private var configObserver: NSObjectProtocol?

    // Playback queue. Everything below runs on the main queue.
    // An item (a clip, tone or file) is played as segments: the pieces
    // scheduled on the player. Streamed clips get a segment per piece as it
    // arrives, so playback starts straight away. Segments stay here until
    // they have really been heard, so a rebuild of the engine (after an audio
    // configuration change) can schedule them again.
    private struct Item {
        let label: String
        var completion: (() -> Void)?
        var ended = false
        var pending: Set<Int> = []
        var converter: AVAudioConverter?
        var sourceFormat: AVAudioFormat?
        var segmentsPlayed = 0
    }
    private struct Segment {
        let buffer: AVAudioPCMBuffer
        let item: Int
        var attempts = 0
        var watchdog: DispatchWorkItem?
    }
    private var items: [Int: Item] = [:]
    private var segments: [Int: Segment] = [:]
    private var nextItemID = 0
    private var nextSegmentID = 0
    /// Bumped on every rebuild and stop; completions from older schedules are ignored.
    private var generation = 0
    private var rebuilding = false
    /// Extra seconds a clip may take before the watchdog rebuilds the audio.
    private let watchdogGrace = 2.0
    private let maxAttempts = 3
    // Restarting a voice-processing engine can itself report a configuration
    // change; allow a few rebuilds in quick succession, then leave it to the
    // watchdog so this can't loop.
    private var recentRebuilds: [Date] = []
    private let maxRebuildsPerBurst = 3
    private let burstWindow: TimeInterval = 5

    private func log(_ message: String) { onLog?(message) }

    /// Where audio goes right now, e.g. "Receiver (iPhone), volume 0.50".
    static func routeDescription() -> String {
        #if os(macOS)
        return "macOS default output"
        #else
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map { "\($0.portType.rawValue) (\($0.portName))" }
        let inputs = session.currentRoute.inputs.map { "\($0.portType.rawValue)" }
        return "out=\(outputs.joined(separator: ", ")) in=\(inputs.joined(separator: ", ")) " +
            "volume=\(String(format: "%.2f", session.outputVolume)) category=\(session.category.rawValue) " +
            "mode=\(session.mode.rawValue) rate=\(Int(session.sampleRate))"
        #endif
    }

    /// Call before CallKit activates the audio session (in the answer action).
    /// macOS has no audio session; the engine's voice processing is enough.
    static func configureSession() {
        #if !os(macOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
            try session.setPreferredIOBufferDuration(0.02)
            // Otherwise iOS silences haptics while the microphone is on.
            try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            DebugLog.shared.log("audio", "audio session configured: playAndRecord/voiceChat")
        } catch {
            DebugLog.shared.log("audio", "audio session configuration failed: \(error)")
        }
        #endif
    }

    // MARK: Lifecycle

    /// Build the audio graph (voice processing, player, microphone tap).
    /// Only once the audio session is active: before that the I/O unit has no
    /// hardware (AURemoteIO error 561017449) and the microphone reports 0 Hz.
    func prepare() throws {
        guard !prepared else { return }
        do {
            try engine.inputNode.setVoiceProcessingEnabled(true)
            log("voice processing enabled")
        } catch {
            log("voice processing failed: \(error)")
            throw error
        }
        engine.attach(player)
        connectGraph()
        prepared = true
        // The engine stops (or loses its output) when the audio configuration
        // changes: voice processing settling, route changes, Bluetooth.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.configurationChanged()
        }
    }

    /// (Re)connect the player and the microphone tap with the current formats.
    private func connectGraph() {
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)
        engine.inputNode.removeTap(onBus: 0)
        captureConverter = nil
        log("formats: mic \(engine.inputNode.outputFormat(forBus: 0)), output \(engine.outputNode.outputFormat(forBus: 0))")
        installMicrophoneTap()
    }

    /// True once the microphone is connected and producing audio for the call.
    var microphoneReady: Bool { captureConverter != nil }

    /// Install the microphone tap if the input has a usable format. Returns success.
    @discardableResult
    private func installMicrophoneTap() -> Bool {
        guard captureConverter == nil else { return true }
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            log("microphone format not available yet (\(inFormat))")
            return false
        }
        guard let converter = AVAudioConverter(from: inFormat, to: sendFormat) else {
            log("no converter from microphone format \(inFormat)")
            return false
        }
        if inFormat.channelCount > 1 {
            // Voice processing can report several channels (9 on the Mac):
            // the processed microphone is channel 0, the rest are references.
            // Mixing them down fails ("SetLayouts failed 'fmt?'") or buries
            // the voice, so take channel 0 alone.
            converter.channelMap = [0]
        }
        captureConverter = converter
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            self?.captured(buffer)
        }
        log("microphone connected: \(inFormat)")
        return true
    }

    /// Keep trying to connect the microphone for a few seconds after the
    /// engine starts (its format can appear late), then rebuild.
    private func ensureMicrophone(attempt: Int = 1) {
        guard running, !microphoneReady else { return }
        if installMicrophoneTap() { return }
        guard attempt < 12 else {
            rebuild("microphone still unavailable after \(attempt) attempts")
            return
        }
        let generation = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.generation == generation else { return }
            self.ensureMicrophone(attempt: attempt + 1)
        }
    }

    /// Called when Home Assistant asks for the microphone.
    func microphoneNeeded() {
        guard !microphoneReady else { return }
        log("listening requested but the microphone isn't connected; retrying")
        if !installMicrophoneTap() { rebuild("microphone unavailable when listening") }
    }

    /// Call from CXProviderDelegate.didActivate (on macOS: right after answering).
    func start() throws {
        try prepare()
        guard !running else { return }
        log("audio route: \(Self.routeDescription())")
        // Formats may have changed since prepare() (the session is active now).
        connectGraph()
        engine.prepare()
        do {
            try engine.start()
        } catch {
            log("engine start failed: \(error)")
            throw error
        }
        player.play()
        running = true
        log("engine started: running=\(engine.isRunning) player playing=\(player.isPlaying) microphone=\(microphoneReady)")
        ensureMicrophone()
    }

    private func configurationChanged() {
        let now = Date()
        recentRebuilds = recentRebuilds.filter { now.timeIntervalSince($0) < burstWindow }
        guard recentRebuilds.count < maxRebuildsPerBurst else {
            log("audio configuration changed again (engine running=\(engine.isRunning)); " +
                "\(recentRebuilds.count) rebuilds in \(Int(burstWindow)) s, leaving it to the watchdog")
            return
        }
        recentRebuilds.append(now)
        rebuild("audio configuration changed (engine running=\(engine.isRunning))")
    }

    /// Stop everything, reconnect with the current formats, start again, and
    /// schedule whatever hadn't been heard yet.
    private func rebuild(_ reason: String) {
        guard running, !rebuilding else {
            if !running { log("\(reason) (not started yet)") }
            return
        }
        rebuilding = true
        defer { rebuilding = false }
        log("\(reason): rebuilding audio; route: \(Self.routeDescription())")
        generation += 1  // completions of the old schedule are ignored
        player.stop()
        engine.stop()
        connectGraph()
        engine.prepare()
        do {
            try engine.start()
        } catch {
            log("engine restart failed: \(error)")
            return
        }
        player.play()
        let pending = segments.keys.sorted()
        log("audio rebuilt: running=\(engine.isRunning) microphone=\(microphoneReady), " +
            "\(items.count) item(s), \(pending.count) piece(s) to play again")
        for id in pending { schedule(id) }
        ensureMicrophone()
    }

    func stop() {
        guard running || prepared else { return }
        running = false
        prepared = false
        generation += 1
        clearQueue()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        log("audio stopped")
        captureConverter = nil
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
    }

    // MARK: Capture

    private func captured(_ buffer: AVAudioPCMBuffer) {
        guard let converter = captureConverter, let onCapture,
              let out = Self.convert(buffer, with: converter, endOfStream: false),
              out.frameLength > 0, let samples = out.int16ChannelData
        else { return }
        onCapture(Data(bytes: samples[0], count: Int(out.frameLength) * 2))
    }

    // MARK: Playback

    /// Start a clip of little-endian 16-bit PCM that arrives in pieces.
    /// Returns a handle, or nil if audio isn't running (the clip is skipped).
    func beginStream(rate: Double, channels: Int, label: String) -> Int? {
        guard running else {
            log("skipped \(label): audio engine not started")
            return nil
        }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate,
                                         channels: AVAudioChannelCount(channels), interleaved: true),
              let converter = AVAudioConverter(from: format, to: playFormat)
        else {
            log("skipped \(label): unsupported format rate=\(rate) channels=\(channels)")
            return nil
        }
        converter.downmix = true
        nextItemID += 1
        items[nextItemID] = Item(label: "\(label) #\(nextItemID)", converter: converter, sourceFormat: format)
        return nextItemID
    }

    /// Play the next piece of a clip as soon as it arrives.
    func appendStream(_ handle: Int, pcm: Data) {
        guard let item = items[handle], let format = item.sourceFormat, let converter = item.converter else { return }
        let frameBytes = 2 * Int(format.channelCount)
        let frames = pcm.count / frameBytes
        guard frames > 0,
              let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { return }
        source.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            memcpy(source.int16ChannelData![0], raw.baseAddress!, frames * frameBytes)
        }
        guard let buffer = Self.convert(source, with: converter, endOfStream: false) else {
            log("\(item.label): couldn't convert a piece from \(format)")
            return
        }
        if buffer.frameLength > 0 { addSegment(buffer, to: handle) }
    }

    /// The clip is complete; `completion` runs (on main) once it's all been heard.
    func endStream(_ handle: Int, completion: @escaping () -> Void) {
        guard var item = items[handle] else { return DispatchQueue.main.async(execute: completion) }
        // Flush what a resampling converter still holds.
        if let converter = item.converter, converter.inputFormat.sampleRate != converter.outputFormat.sampleRate,
           let tail = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: 4096) {
            var error: NSError?
            _ = converter.convert(to: tail, error: &error) { _, status in
                status.pointee = .endOfStream
                return nil
            }
            if tail.frameLength > 0 { addSegment(tail, to: handle) }
        }
        item = items[handle] ?? item
        item.ended = true
        item.completion = completion
        items[handle] = item
        if item.pending.isEmpty { complete(handle) }
    }

    /// Play a whole clip of little-endian 16-bit PCM.
    func play(pcm: Data, rate: Double, channels: Int, completion: @escaping () -> Void) {
        guard let handle = beginStream(rate: rate, channels: channels, label: "clip") else {
            return DispatchQueue.main.async(execute: completion)
        }
        appendStream(handle, pcm: pcm)
        endStream(handle, completion: completion)
    }

    /// Play an audio file (mp3, wav, m4a...).
    func play(file url: URL, completion: @escaping () -> Void) {
        guard running, let file = try? AVAudioFile(forReading: url),
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: source)) != nil,
              let converter = AVAudioConverter(from: source.format, to: playFormat)
        else {
            log("skipped media file: engine running=\(running), couldn't read \(url.lastPathComponent)")
            return DispatchQueue.main.async(execute: completion)
        }
        converter.downmix = true
        guard let buffer = Self.convert(source, with: converter, endOfStream: true), buffer.frameLength > 0 else {
            log("skipped media file: conversion from \(source.format) failed")
            return DispatchQueue.main.async(execute: completion)
        }
        playWhole(buffer, label: "media", completion: completion)
    }

    func play(tone: Tone, completion: @escaping () -> Void) {
        guard running else {
            log("skipped tone \(tone.rawValue): audio engine not started")
            return DispatchQueue.main.async(execute: completion)
        }
        let samples = tone.samples(rate: playFormat.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { ptr in
            buffer.floatChannelData![0].update(from: ptr.baseAddress!, count: samples.count)
        }
        playWhole(buffer, label: "tone \(tone.rawValue)", completion: completion)
    }

    /// A short tap with the listening beep, for when the phone is at your ear.
    /// iOS only plays haptics while the app is on screen.
    func buzz() {
        #if os(iOS)
        DispatchQueue.main.async {
            let generator = UIImpactFeedbackGenerator(style: .heavy)
            generator.impactOccurred()
        }
        #endif
    }

    /// The caller interrupted: stop at once and drop everything queued.
    /// Home Assistant doesn't expect "played" for what was dropped.
    func stopPlayback() {
        let dropped = items.count
        generation += 1
        player.stop()
        clearQueue()
        if running { player.play() }
        log("playback stopped (interrupted), dropped \(dropped) item(s)")
    }

    private func clearQueue() {
        for segment in segments.values { segment.watchdog?.cancel() }
        segments.removeAll()
        items.removeAll()
    }

    private func playWhole(_ buffer: AVAudioPCMBuffer, label: String, completion: @escaping () -> Void) {
        nextItemID += 1
        let handle = nextItemID
        items[handle] = Item(label: "\(label) #\(handle)")
        addSegment(buffer, to: handle)
        endStream(handle, completion: completion)
    }

    private func addSegment(_ buffer: AVAudioPCMBuffer, to handle: Int) {
        guard items[handle] != nil else { return }
        nextSegmentID += 1
        segments[nextSegmentID] = Segment(buffer: buffer, item: handle)
        items[handle]?.pending.insert(nextSegmentID)
        schedule(nextSegmentID)
    }

    private func schedule(_ id: Int) {
        guard var segment = segments[id], let item = items[segment.item] else { return }
        segment.attempts += 1
        segment.watchdog?.cancel()
        let generation = generation
        let seconds = Double(segment.buffer.frameLength) / segment.buffer.format.sampleRate
        // If it hasn't been heard by then, the output is stuck: rebuild.
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, self.generation == generation, let stuck = self.segments[id] else { return }
            if stuck.attempts >= self.maxAttempts {
                self.log("\(item.label): a piece still didn't play after \(stuck.attempts) attempts; skipping it")
                self.segmentDone(id)
            } else {
                self.rebuild("\(item.label) didn't finish in time")
            }
        }
        segment.watchdog = watchdog
        segments[id] = segment
        // Pieces queue up on the player, so allow for everything ahead of this one.
        let queued = segments.values.reduce(0.0) { total, other in
            total + Double(other.buffer.frameLength) / other.buffer.format.sampleRate
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + queued + watchdogGrace, execute: watchdog)

        if !player.isPlaying { player.play() }
        if item.segmentsPlayed == 0 && item.pending.count <= 1 && segment.attempts == 1 {
            log("playing \(item.label); engine running=\(engine.isRunning) player playing=\(player.isPlaying)")
        } else if segment.attempts > 1 {
            log("\(item.label): replaying a piece (attempt \(segment.attempts))")
        }
        player.scheduleBuffer(segment.buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.segmentDone(id)
            }
        }
    }

    private func segmentDone(_ id: Int) {
        guard let segment = segments.removeValue(forKey: id) else { return }
        segment.watchdog?.cancel()
        guard var item = items[segment.item] else { return }
        item.pending.remove(id)
        item.segmentsPlayed += 1
        items[segment.item] = item
        if item.ended && item.pending.isEmpty { complete(segment.item) }
    }

    private func complete(_ handle: Int) {
        guard let item = items.removeValue(forKey: handle) else { return }
        log("\(item.label) finished (\(item.segmentsPlayed) piece(s))")
        item.completion?()
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter,
                                endOfStream: Bool) -> AVAudioPCMBuffer? {
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
            return nil
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = endOfStream ? .endOfStream : .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        return status == .error ? nil : out
    }
}

/// Short sounds generated on the phone.
enum Tone: String {
    case preannounce  // two rising notes before Home Assistant speaks
    case listen       // short beep: "your turn"

    func samples(rate: Double) -> [Float] {
        let notes: [(freq: Double, seconds: Double)] = switch self {
        case .preannounce: [(660, 0.15), (0, 0.05), (880, 0.2), (0, 0.15)]
        case .listen: [(990, 0.08), (0, 0.05)]
        }
        var out: [Float] = []
        for note in notes {
            let count = Int(note.seconds * rate)
            for i in 0..<count {
                // Fade in/out over 5 ms to avoid clicks.
                let edge = min(Double(i), Double(count - i)) / (0.005 * rate)
                let gain = min(1, edge) * 0.3
                out.append(Float(sin(2 * .pi * note.freq * Double(i) / rate) * gain))
            }
        }
        return out
    }
}
