import AVFoundation
import Combine

/// Plays a saved line of a call, one at a time.
@MainActor
final class ClipPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    /// The line playing now.
    @Published private(set) var playing: UUID?

    private var player: AVAudioPlayer?

    /// How far through the playing line, 0...1.
    var progress: Double {
        guard let player, player.duration > 0 else { return 0 }
        return min(max(player.currentTime / player.duration, 0), 1)
    }

    /// Play the line, or stop it if it's the one playing.
    func toggle(_ lineID: UUID, audio: Data?) {
        if playing == lineID { return stop() }
        stop()
        guard let audio, let player = try? AVAudioPlayer(data: audio, fileTypeHint: AVFileType.m4a.rawValue) else {
            DebugLog.shared.log("replay", "couldn't open the saved audio")
            return
        }
        #if !os(macOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        #endif
        player.delegate = self
        guard player.play() else { return }
        self.player = player
        playing = lineID
    }

    /// Stop playing. When a call is starting, leave the audio session to it
    /// (`releaseAudio: false`): it's the same session.
    func stop(releaseAudio: Bool = true) {
        player?.stop()
        finished(releaseAudio: releaseAudio)
    }

    private func finished(releaseAudio: Bool = true) {
        guard player != nil else { return }
        player = nil
        playing = nil
        #if !os(macOS)
        if releaseAudio {
            // Deactivating can block for a while; keep it off the main thread.
            DispatchQueue.global(qos: .userInitiated).async {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        #endif
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if self.player === player { self.finished() }
        }
    }
}
