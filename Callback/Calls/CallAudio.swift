import AVFoundation

/// Microphone capture and speaker playback for one call.
///
/// Capture runs through Apple's voice processing (echo cancellation, noise
/// suppression) and is converted to what Home Assistant's speech-to-text
/// expects: 16 kHz, 16-bit, mono PCM. Playback accepts PCM at any rate.
final class CallAudio {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private let sendFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    private var captureConverter: AVAudioConverter?
    private(set) var running = false

    /// Called on the audio thread with 16 kHz mono Int16 PCM.
    var onCapture: ((Data) -> Void)?
    /// Debug log lines (any thread).
    var onLog: ((String) -> Void)?
    private var configObserver: NSObjectProtocol?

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
            DebugLog.shared.log("audio", "audio session configured: playAndRecord/voiceChat")
        } catch {
            DebugLog.shared.log("audio", "audio session configuration failed: \(error)")
        }
        #endif
    }

    /// Call from CXProviderDelegate.didActivate (on macOS: right after answering).
    func start() throws {
        guard !running else { return }
        log("audio route: \(Self.routeDescription())")
        let input = engine.inputNode
        do {
            try input.setVoiceProcessingEnabled(true)
            log("voice processing enabled")
        } catch {
            log("voice processing failed: \(error)")
            throw error
        }

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)

        let inFormat = input.outputFormat(forBus: 0)
        log("mic format: \(inFormat), output format: \(engine.outputNode.outputFormat(forBus: 0))")
        let converter = AVAudioConverter(from: inFormat, to: sendFormat)
        converter?.downmix = true  // voice processing may report several channels
        captureConverter = converter
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            self?.captured(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            log("engine start failed: \(error)")
            throw error
        }
        player.play()
        running = true
        log("engine started: running=\(engine.isRunning) player playing=\(player.isPlaying)")

        // The engine stops itself when the audio configuration changes (route
        // change, Bluetooth connecting, CallKit switching speaker/earpiece).
        // Restart it, or everything played afterwards is silent.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.restartAfterConfigurationChange()
        }
    }

    private func restartAfterConfigurationChange() {
        guard running else { return }
        log("audio configuration changed (engine running=\(engine.isRunning)); route: \(Self.routeDescription())")
        guard !engine.isRunning else { return }
        do {
            engine.prepare()
            try engine.start()
            player.play()
            log("engine restarted: running=\(engine.isRunning)")
        } catch {
            log("engine restart failed: \(error)")
        }
    }

    func stop() {
        guard running else { return }
        running = false
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        log("audio stopped")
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

    /// Play little-endian 16-bit PCM. `completion` runs on the main queue.
    func play(pcm: Data, rate: Double, channels: Int, completion: @escaping () -> Void) {
        let frames = pcm.count / (2 * max(channels, 1))
        guard running else {
            log("skipped clip: audio engine not started")
            return DispatchQueue.main.async(execute: completion)
        }
        guard frames > 0 else {
            log("skipped clip: no audio data")
            return DispatchQueue.main.async(execute: completion)
        }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate,
                                         channels: AVAudioChannelCount(channels), interleaved: true),
              let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else {
            log("skipped clip: unsupported format rate=\(rate) channels=\(channels)")
            return DispatchQueue.main.async(execute: completion)
        }
        source.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            memcpy(source.int16ChannelData![0], raw.baseAddress!, frames * 2 * channels)
        }
        schedule(source, completion: completion)
    }

    /// Play an audio file (mp3, wav, m4a...).
    func play(file url: URL, completion: @escaping () -> Void) {
        guard running, let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil
        else {
            log("skipped media file: engine running=\(running), couldn't read \(url.lastPathComponent)")
            return DispatchQueue.main.async(execute: completion)
        }
        schedule(buffer, completion: completion)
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
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
            DispatchQueue.main.async(execute: completion)
        }
    }

    private func schedule(_ source: AVAudioPCMBuffer, completion: @escaping () -> Void) {
        guard let converter = AVAudioConverter(from: source.format, to: playFormat) else {
            log("skipped clip: no converter from \(source.format)")
            return DispatchQueue.main.async(execute: completion)
        }
        converter.downmix = true
        guard let buffer = Self.convert(source, with: converter, endOfStream: true), buffer.frameLength > 0 else {
            log("skipped clip: conversion from \(source.format) failed")
            return DispatchQueue.main.async(execute: completion)
        }
        if !engine.isRunning { restartAfterConfigurationChange() }
        if !player.isPlaying { player.play() }
        let seconds = Double(buffer.frameLength) / playFormat.sampleRate
        log("playing clip: \(source.frameLength) frames @ \(Int(source.format.sampleRate)) Hz -> " +
            "\(String(format: "%.2f", seconds)) s; engine running=\(engine.isRunning) player playing=\(player.isPlaying)")
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.log("clip finished playing")
            DispatchQueue.main.async(execute: completion)
        }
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
