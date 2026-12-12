import Accelerate
import AVFoundation
import Foundation
import os
import Synchronization

/// One `AVAudioEngine` per session: mic tap while listening, a 24 kHz mono reply
/// player for ElevenLabs PCM, and an earcon player. The engine runs for the whole session, which
/// also keeps the app alive in the background (`audio` background mode).
///
/// Methods are called from the main actor; the tap and completion callbacks run on audio threads
/// and only touch thread-safe state.
nonisolated final class SessionAudio: @unchecked Sendable {
    static let replyFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!

    private let engine = AVAudioEngine()
    private let replyPlayer = AVAudioPlayerNode()
    private let earconPlayer = AVAudioPlayerNode()
    private let earcons = Earcons()
    /// The stream the installed input tap feeds; `nil` while no tap is installed.
    private let tapContinuation = Mutex<AsyncStream<CapturedAudio>.Continuation?>(nil)
    /// True from `startReplyPlayback` until `stopReply`.
    private let replyStarted = Mutex(false)
    private let level = InputLevel()
    private(set) var isRunning = false
    private var configurationObserver: NSObjectProtocol?
    /// Called on the main actor when the engine could not restart after a route change.
    var onFailure: (@MainActor () -> Void)?

    init() {
        engine.attach(replyPlayer)
        engine.attach(earconPlayer)
        engine.connect(replyPlayer, to: engine.mainMixerNode, format: Self.replyFormat)
        engine.connect(earconPlayer, to: engine.mainMixerNode, format: Earcons.format)
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartAfterConfigurationChange() }
        }
    }

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }

    func start() throws {
        guard !isRunning else { return }
        // Touch the input node so the graph includes the microphone before starting.
        _ = engine.inputNode
        engine.prepare()
        try engine.start()
        earconPlayer.play()
        isRunning = true
    }

    func stop() {
        isRunning = false
        removeInputTap()
        replyPlayer.stop()
        earconPlayer.stop()
        engine.stop()
    }

    /// The engine stops itself when the audio route changes, e.g. when CarPlay or a Bluetooth device
    /// switches to its voice channel a moment after activation. The microphone's format may have
    /// changed too, so the tap is installed again (`SpeechInput` rebuilds its converter for it).
    @MainActor private func restartAfterConfigurationChange() {
        guard isRunning else { return }
        Log.audio.info("Audio configuration changed; restarting the engine")
        let continuation = tapContinuation.withLock { $0 }
        if continuation != nil { engine.inputNode.removeTap(onBus: 0) }
        do {
            _ = engine.inputNode
            engine.prepare()
            try engine.start()
            earconPlayer.play()
            if replyStarted.withLock({ $0 }) { replyPlayer.play() }
            if let continuation { try installTap(feeding: continuation) }
        } catch {
            Log.audio.error("Engine restart failed")
            tapContinuation.withLock { $0 = nil }
            onFailure?()
        }
    }

    // MARK: Earcons

    func play(_ earcon: Earcon) {
        guard isRunning, let buffer = earcons.buffer(for: earcon) else { return }
        if !earconPlayer.isPlaying { earconPlayer.play() }
        earconPlayer.scheduleBuffer(buffer, at: nil, options: [.interrupts])
    }

    // MARK: Microphone

    /// Installs the input tap. Every buffer is copied and queued in the microphone's own format;
    /// `SpeechInput` converts the queue for the analyzer once that is ready, so the tap can go in
    /// before the analyzer is set up.
    func installInputTap(continuation: AsyncStream<CapturedAudio>.Continuation) throws {
        removeInputTap()
        try installTap(feeding: continuation)
    }

    private func installTap(feeding continuation: AsyncStream<CapturedAudio>.Continuation) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            throw AudioSessionManager.Failure.busy
        }
        let block = Self.makeTapBlock(level: level, continuation: continuation)
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: block)
        tapContinuation.withLock { $0 = continuation }
    }

    /// The latest microphone level, 0…1. Zero while no tap is installed.
    var inputLevel: Float { level.value }

    func removeInputTap() {
        let wasInstalled = tapContinuation.withLock { value -> Bool in
            defer { value = nil }
            return value != nil
        }
        if wasInstalled { engine.inputNode.removeTap(onBus: 0) }
        level.update(0)
    }

    /// Built in a nonisolated static context so the closure is not main-actor isolated
    /// (it runs on an audio thread).
    private static func makeTapBlock(level: InputLevel, continuation: AsyncStream<CapturedAudio>.Continuation) -> AVAudioNodeTapBlock {
        { buffer, _ in
            level.update(normalizedLevel(of: buffer))
            // The engine may reuse `buffer` once the block returns.
            if let copy = copy(of: buffer) {
                continuation.yield(CapturedAudio(copy))
            }
        }
    }

    private static func copy(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength)
        else { return nil }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(source, destination) {
            guard let fromData = from.mData, let toData = to.mData else { return nil }
            memcpy(toData, fromData, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        return copy
    }

    /// RMS of the first channel, mapped from roughly -55 dB (room tone) … -15 dB (close speech) onto 0…1.
    private static func normalizedLevel(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var meanSquare: Float = 0
        vDSP_measqv(samples, 1, &meanSquare, vDSP_Length(buffer.frameLength))
        let decibels = 10 * log10(max(meanSquare, 1e-10))
        return min(max((decibels + 55) / 40, 0), 1)
    }

    // MARK: Reply playback

    /// Converts 16-bit LE PCM (24 kHz mono) into a Float32 buffer and schedules it.
    /// `completion` fires on an audio thread once the buffer was played back (or dropped).
    @discardableResult
    func scheduleReply(pcm16 data: Data, completion: @escaping @Sendable () -> Void) -> Int {
        let frames = data.count / 2
        guard isRunning, frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: Self.replyFormat, frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0]
        else {
            completion()
            return 0
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for index in 0..<frames {
                channel[index] = Float(Int16(littleEndian: samples[index])) / 32768.0
            }
        }
        replyPlayer.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
            completion()
        }
        return frames
    }

    func startReplyPlayback() {
        guard isRunning, !replyPlayer.isPlaying else { return }
        replyStarted.withLock { $0 = true }
        replyPlayer.play()
    }

    /// Stops the reply and drops queued buffers (their completions still fire).
    func stopReply() {
        replyStarted.withLock { $0 = false }
        replyPlayer.stop()
    }
}

/// The microphone level, written by the tap and read by the UI.
nonisolated final class InputLevel: Sendable {
    private let storage = Mutex<Float>(0)

    var value: Float { storage.withLock { $0 } }

    func update(_ value: Float) {
        storage.withLock { $0 = value }
    }
}

/// A copied microphone buffer on its way from the tap to the speech analyzer.
typealias CapturedAudio = UncheckedBox<AVAudioPCMBuffer>

/// Wraps a non-Sendable reference for use on a single other thread.
nonisolated final class UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
