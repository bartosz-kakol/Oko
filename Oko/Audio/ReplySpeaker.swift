import Foundation
import os
import OkoKit

/// Speaks the reply text of one model call.
///
/// Phrases go to the ElevenLabs socket; audio is scheduled on the session's reply player.
/// On any failure trigger, the rest of the reply is spoken with `AVSpeechSynthesizer`.
final class ReplySpeechSegment {
    static let playbackThresholdFrames = 4_800 // 200 ms at 24 kHz
    static let firstAudioTimeout: Duration = .milliseconds(2500)
    static let audioGapTimeout: Duration = .seconds(3)

    private let audio: SessionAudio
    private let fallback: FallbackSpeaker
    private let locale: Locale
    private let connection: (any TTSConnectionProtocol)?

    private var chunker = PhraseChunker()
    private var phrases: [String] = []
    /// Cumulative end offset (in characters, including the trailing space) of each phrase.
    private var phraseEnds: [Int] = []
    private var charsCovered = 0
    private var bufferedFrames = 0
    private var outstandingBuffers = 0
    private var receivedFinal = false
    private var textFinished = false
    private var usingFallback = false
    private var fallbackNextPhrase = 0
    private var cancelled = false
    private var lastAudioAt: ContinuousClock.Instant?
    private var firstPhraseSentAt: ContinuousClock.Instant?
    private var watchdog: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    private var finishWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var isFinished = false

    /// `connection == nil` means on-device speech only (e.g. the TTS socket could not be built).
    init(audio: SessionAudio, fallback: FallbackSpeaker, locale: Locale, connection: (any TTSConnectionProtocol)?) {
        self.audio = audio
        self.fallback = fallback
        self.locale = locale
        self.connection = connection
        if connection == nil { usingFallback = true }
    }

    /// Opens the socket. Call when the chat response's HTTP 200 headers arrive.
    func open() {
        guard let connection, !cancelled else { return }
        eventsTask = Task { [weak self] in
            for await event in connection.events {
                self?.handle(event)
            }
        }
        Task { await connection.connect() }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.checkTimeouts()
            }
        }
    }

    func add(_ delta: String) {
        guard !cancelled else { return }
        for phrase in chunker.append(delta) { emit(phrase) }
    }

    /// `message_stop`: flush the chunker and send end-of-input.
    func finishText() {
        guard !cancelled, !textFinished else { return }
        for phrase in chunker.flush() { emit(phrase) }
        textFinished = true
        if phrases.isEmpty {
            // No text in this model call: send nothing, close with 1000 (nothing is billed).
            connection?.close()
            complete()
            return
        }
        if usingFallback {
            Task { await self.finishFallbackWhenIdle() }
        } else {
            connection?.endInput()
        }
        evaluateCompletion()
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        connection?.close()
        audio.stopReply()
        fallback.stop()
        complete()
    }

    /// Returns once this segment's audio has finished playing.
    func waitUntilFinished() async {
        guard !isFinished else { return }
        await withCheckedContinuation { finishWaiters.append($0) }
    }

    // MARK: Phrases

    private func emit(_ phrase: String) {
        phrases.append(phrase)
        phraseEnds.append((phraseEnds.last ?? 0) + phrase.count + 1)
        if usingFallback {
            speakFallbackPhrasesIfReady()
        } else {
            connection?.send(phrase: phrase)
            if firstPhraseSentAt == nil { firstPhraseSentAt = .now }
        }
    }

    // MARK: Socket events

    private func handle(_ event: TTSEvent) {
        guard !cancelled, !usingFallback else { return }
        switch event {
        case .opened:
            break
        case .audio(let pcm, let chars):
            lastAudioAt = .now
            charsCovered += chars
            outstandingBuffers += 1
            bufferedFrames += audio.scheduleReply(pcm16: pcm) { [weak self] in
                Task { @MainActor in self?.bufferPlayed() }
            }
            if bufferedFrames >= Self.playbackThresholdFrames { audio.startReplyPlayback() }
        case .final:
            receivedFinal = true
            audio.startReplyPlayback()
            evaluateCompletion()
        case .failed(let failure):
            Log.audio.info("TTS failed: \(String(describing: failure), privacy: .public)")
            startFallback()
        case .closed:
            if !receivedFinal && hasUnvoicedPhrases {
                startFallback()
            } else {
                receivedFinal = true
                audio.startReplyPlayback()
                evaluateCompletion()
            }
        }
    }

    private func bufferPlayed() {
        outstandingBuffers = max(0, outstandingBuffers - 1)
        evaluateCompletion()
    }

    private var hasUnvoicedPhrases: Bool {
        guard let lastEnd = phraseEnds.last else { return false }
        return charsCovered < lastEnd - 1
    }

    private func checkTimeouts() {
        guard !cancelled, !usingFallback, !isFinished else { return }
        let now = ContinuousClock.now
        if let sent = firstPhraseSentAt, lastAudioAt == nil, now - sent > Self.firstAudioTimeout {
            Log.audio.info("TTS: no audio in time")
            startFallback()
        } else if let last = lastAudioAt, !receivedFinal, hasUnvoicedPhrases, now - last > Self.audioGapTimeout {
            Log.audio.info("TTS: audio gap")
            startFallback()
        }
    }

    // MARK: Fallback

    private func startFallback() {
        guard !usingFallback, !cancelled else { return }
        usingFallback = true
        watchdog?.cancel()
        connection?.close()
        // The first phrase not fully covered by the audio received so far.
        fallbackNextPhrase = phraseEnds.firstIndex { $0 - 1 > charsCovered } ?? phrases.count
        audio.startReplyPlayback()
        speakFallbackPhrasesIfReady()
        if textFinished {
            Task { await self.finishFallbackWhenIdle() }
        }
    }

    /// Already scheduled PCM plays first; then the remaining phrases are spoken on device.
    private func speakFallbackPhrasesIfReady() {
        guard usingFallback, !cancelled, outstandingBuffers == 0 else { return }
        while fallbackNextPhrase < phrases.count {
            fallback.speak(phrases[fallbackNextPhrase], locale: locale)
            fallbackNextPhrase += 1
        }
    }

    private func finishFallbackWhenIdle() async {
        while outstandingBuffers > 0, !cancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        speakFallbackPhrasesIfReady()
        await fallback.waitUntilIdle()
        if fallbackNextPhrase >= phrases.count { complete() }
    }

    // MARK: Completion

    private func evaluateCompletion() {
        guard !isFinished else { return }
        if usingFallback {
            speakFallbackPhrasesIfReady()
            return
        }
        if textFinished, receivedFinal, outstandingBuffers == 0 {
            connection?.close()
            complete()
        }
    }

    private func complete() {
        guard !isFinished else { return }
        isFinished = true
        watchdog?.cancel()
        eventsTask?.cancel()
        let waiters = finishWaiters
        finishWaiters = []
        for waiter in waiters { waiter.resume() }
    }
}
