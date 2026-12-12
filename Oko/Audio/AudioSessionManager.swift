import os
import AVFoundation
import Foundation

/// Configures and activates the shared `AVAudioSession` for an Oko session.
/// Activation can block, so it runs off the main thread.
nonisolated enum AudioSessionManager {
    enum Failure: Error { case busy }

    /// Waits between activation attempts, about 3 s in all. Siri can keep the audio for a while
    /// after handing off to Oko, longest in CarPlay.
    static let retryDelays: [Duration] = [150, 250, 400, 600, 800, 800].map { .milliseconds($0) }

    /// Activates `.playAndRecord`, retrying while another session (usually Siri's) holds the audio.
    /// Returns how other audio is actually treated: `.pause` falls back to `.duck` when iOS doesn't
    /// let Oko interrupt other apps, which it allows only in the foreground.
    @concurrent static func activate(otherAudio preferred: MusicDuringSession) async throws -> MusicDuringSession {
        let session = AVAudioSession.sharedInstance()
        var otherAudio = preferred
        var lastError: Error?
        for attempt in 0...retryDelays.count {
            if attempt > 0 { try? await Task.sleep(for: retryDelays[attempt - 1]) }
            do {
                try session.setCategory(.playAndRecord, mode: .default, options: options(otherAudio))
                try session.setActive(true)
                return otherAudio
            } catch {
                lastError = error
                let code = (error as NSError).code
                if otherAudio == .pause, code == AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue {
                    Log.audio.info("Can't pause other audio from the background; ducking it instead")
                    otherAudio = .duck
                } else {
                    Log.audio.error("setActive failed (attempt \(attempt, privacy: .public), code \(code, privacy: .public))")
                }
            }
        }
        throw lastError ?? Failure.busy
    }

    /// Lets other audio play alongside an active session that paused it, ducked. A music tool calls
    /// this before starting playback: otherwise the music app would interrupt, and end, the session.
    @concurrent static func allowOtherAudio() async {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: options(.duck))
        } catch {
            Log.audio.error("Could not switch to ducking (code \((error as NSError).code, privacy: .public))")
        }
    }

    /// `notifyOthers` tells the apps Oko paused that they may resume.
    static func deactivate(notifyOthers: Bool = true) {
        Task.detached {
            try? AVAudioSession.sharedInstance().setActive(false, options: notifyOthers ? .notifyOthersOnDeactivation : [])
        }
    }

    private static func options(_ otherAudio: MusicDuringSession) -> AVAudioSession.CategoryOptions {
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP]
        // Without a mixing option the session is exclusive: activating it pauses other apps.
        if otherAudio == .duck { options.insert(.duckOthers) }
        return options
    }
}
