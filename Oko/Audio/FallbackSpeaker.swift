import AVFoundation
import Foundation

/// On-device voice used when ElevenLabs fails.
final class FallbackSpeaker: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()
    private var pending = 0
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
    }

    var isSpeaking: Bool { pending > 0 }

    /// One utterance per phrase.
    func speak(_ phrase: String, locale: Locale) {
        let utterance = AVSpeechUtterance(string: phrase)
        utterance.voice = Self.voice(for: locale)
        pending += 1
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        pending = 0
        resumeWaiters()
    }

    /// Returns once every queued utterance has finished.
    func waitUntilIdle() async {
        guard pending > 0 else { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private func resumeWaiters() {
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Prefers premium, then enhanced, then default quality for the recognition language.
    static func voice(for locale: Locale) -> AVSpeechSynthesisVoice? {
        let language = locale.language.languageCode?.identifier ?? "en"
        let region = locale.region?.identifier
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) }
        func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
            var score = 0
            switch voice.quality {
            case .premium: score += 30
            case .enhanced: score += 20
            default: score += 10
            }
            if let region, voice.language.hasSuffix(region) { score += 5 }
            return score
        }
        if let best = candidates.max(by: { rank($0) < rank($1) }) { return best }
        let tag = region.map { "\(language)-\($0)" } ?? language
        return AVSpeechSynthesisVoice(language: tag)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.utteranceEnded() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.utteranceEnded() }
    }

    private func utteranceEnded() {
        pending = max(0, pending - 1)
        if pending == 0 { resumeWaiters() }
    }
}
