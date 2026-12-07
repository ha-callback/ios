import AVFoundation
import CryptoKit
import Foundation

/// Audio heard or spoken for one line of a call: little-endian 16-bit PCM.
struct RecordedAudio: Sendable {
    var pcm: Data
    let rate: Double
    let channels: Int

    var seconds: Double { Double(pcm.count) / Double(2 * max(channels, 1)) / rate }
}

/// Turns recorded PCM into AAC (an .m4a file's bytes): about a tenth of
/// the size, and AVAudioPlayer plays it straight from memory.
enum AudioClipEncoder {
    static func m4a(_ audio: RecordedAudio) -> Data? {
        guard !audio.pcm.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: audio.rate,
                                         channels: AVAudioChannelCount(audio.channels), interleaved: true)
        else { return nil }
        let frames = audio.pcm.count / (2 * audio.channels)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        audio.pcm.withUnsafeBytes { raw in
            memcpy(buffer.int16ChannelData![0], raw.baseAddress!, frames * 2 * audio.channels)
        }

        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: audio.rate,
            AVNumberOfChannelsKey: audio.channels,
            AVEncoderBitRateKey: 32_000 * audio.channels,
        ]
        do {
            try write(buffer, to: url, settings: settings)
        } catch {
            // Some rates don't allow that bit rate; let the encoder choose.
            settings.removeValue(forKey: AVEncoderBitRateKey)
            guard (try? write(buffer, to: url, settings: settings)) != nil else { return nil }
        }
        return try? Data(contentsOf: url)
    }

    private static func write(_ buffer: AVAudioPCMBuffer, to url: URL, settings: [String: Any]) throws {
        // Scoped so the file is closed (and complete) before it's read.
        let file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: .pcmFormatInt16, interleaved: true)
        try file.write(from: buffer)
    }
}

/// Where each line's audio is kept, by the line's id.
protocol CallAudioStore: Sendable {
    /// Encode and keep a line's audio. Returns the bytes stored, or nil.
    func save(_ audio: RecordedAudio, for lineID: UUID) -> Int?
    /// The line's audio as .m4a bytes.
    func load(_ lineID: UUID) -> Data?
    func delete(_ lineIDs: [UUID])
    func deleteAll()
}

/// Each line's audio in its own file in Application Support, sealed with
/// the call history's key (AES-GCM), on this device only.
struct FileCallAudioStore: CallAudioStore {
    let directory: URL?
    private let key: SymmetricKey

    init(directory: URL? = FileCallAudioStore.defaultDirectory,
         key: SymmetricKey = FileCallHistoryStore.keychainKey()) {
        self.directory = directory
        self.key = key
    }

    static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "call-audio", directoryHint: .isDirectory)
    }

    private func url(_ lineID: UUID) -> URL? {
        directory?.appending(path: "\(lineID.uuidString).sealed")
    }

    func save(_ audio: RecordedAudio, for lineID: UUID) -> Int? {
        guard let directory, let url = url(lineID),
              let m4a = AudioClipEncoder.m4a(audio),
              let sealed = try? AES.GCM.seal(m4a, using: key).combined
        else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(macOS)
        let options: Data.WritingOptions = .atomic
        #else
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #endif
        guard (try? sealed.write(to: url, options: options)) != nil else { return nil }
        return sealed.count
    }

    func load(_ lineID: UUID) -> Data? {
        guard let url = url(lineID),
              let sealed = try? Data(contentsOf: url),
              let box = try? AES.GCM.SealedBox(combined: sealed)
        else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    func delete(_ lineIDs: [UUID]) {
        for id in lineIDs {
            if let url = url(id) { try? FileManager.default.removeItem(at: url) }
        }
    }

    func deleteAll() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }
}
