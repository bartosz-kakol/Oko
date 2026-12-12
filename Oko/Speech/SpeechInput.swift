import AVFoundation
import Foundation
import Observation
import os
import Speech

nonisolated enum SpeechInputEvent: Sendable {
    /// Tentative text for the current audio range (replaces the previous volatile text).
    case volatile(String)
    /// Finalized text, appended to the committed transcript.
    case finalized(String)
}

nonisolated enum SpeechInputError: Error, Sendable {
    case unsupportedLocale
    case audioUnavailable
}

/// On-device transcription of one utterance. Abstracted for the UI test mode.
protocol SpeechInputting: AnyObject {
    /// Starts listening. The microphone is captured from the start, while the recognizer is still
    /// being set up. Events arrive on the returned stream until `finish()` or `cancel()`.
    func start(language: AssistantLanguage, hints: [String], audio: SessionAudio) async throws -> AsyncStream<SpeechInputEvent>
    /// Applies recognition hints that became ready after listening started.
    func applyHints(_ hints: [String]) async
    /// Stops capturing the microphone. Audio already captured is still transcribed by `finish()`.
    func stopCapture()
    /// Stops input and returns the final transcript (≤ 1.5 s once the recognizer is set up).
    func finish() async -> String
    func cancel()
}

/// `SpeechAnalyzer` + `SpeechTranscriber` (or `DictationTranscriber`).
final class SpeechInput: SpeechInputting {
    static let finalizeTimeout: Duration = .milliseconds(1500)
    /// Captured buffers kept while the recognizer is still being set up (about 20 s of audio).
    static let maxBacklog = 256

    private var analyzer: SpeechAnalyzer?
    private var captureContinuation: AsyncStream<CapturedAudio>.Continuation?
    private var setupTask: Task<Void, Error>?
    private var converterTask: Task<Void, Never>?
    private var resultsTask: Task<Void, Never>?
    private var eventContinuation: AsyncStream<SpeechInputEvent>.Continuation?
    private weak var audio: SessionAudio?
    private var committed: [String] = []
    private var lastVolatile = ""

    // MARK: Module selection

    /// Builds the preferred module for the language: `SpeechTranscriber` when it supports the
    /// locale on device, otherwise `DictationTranscriber`.
    static func makeModule(for language: AssistantLanguage) async throws -> any SpeechModule {
        for locale in language.preferredRecognitionLocales {
            if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                return SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
            }
        }
        for locale in language.preferredRecognitionLocales {
            if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
                let preset = DictationTranscriber.Preset.progressiveLongDictation
                return DictationTranscriber(
                    locale: supported,
                    contentHints: preset.contentHints,
                    transcriptionOptions: preset.transcriptionOptions.union([.punctuation]),
                    reportingOptions: preset.reportingOptions.union([.volatileResults]),
                    attributeOptions: []
                )
            }
        }
        throw SpeechInputError.unsupportedLocale
    }

    // MARK: SpeechInputting

    func start(language: AssistantLanguage, hints: [String], audio: SessionAudio) async throws -> AsyncStream<SpeechInputEvent> {
        cancel()
        committed = []
        lastVolatile = ""
        self.audio = audio

        // Capture first. Setting up the recognizer takes a moment, and anything said meanwhile is
        // queued here instead of lost.
        let (captured, captureContinuation) = AsyncStream<CapturedAudio>.makeStream(bufferingPolicy: .bufferingNewest(Self.maxBacklog))
        self.captureContinuation = captureContinuation
        try audio.installInputTap(continuation: captureContinuation)

        let (events, eventContinuation) = AsyncStream<SpeechInputEvent>.makeStream()
        self.eventContinuation = eventContinuation

        let setup = Task { try await self.setUp(language: language, hints: hints, captured: captured) }
        setupTask = setup
        do {
            try await setup.value
        } catch is CancellationError {
            // `cancel()` ran meanwhile and already cleaned up; the stream is finished.
            return events
        } catch {
            cancel()
            throw error
        }
        return events
    }

    /// Builds and starts the analyzer, which reads the captured audio from its beginning.
    private func setUp(language: AssistantLanguage, hints: [String], captured: AsyncStream<CapturedAudio>) async throws {
        let module = try await Self.makeModule(for: language)
        let analyzer = SpeechAnalyzer(modules: [module])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw SpeechInputError.audioUnavailable
        }
        try await analyzer.prepareToAnalyze(in: format)
        if !hints.isEmpty {
            try? await analyzer.setContext(Self.context(hints))
        }
        try Task.checkCancellation()

        self.analyzer = analyzer
        let (inputs, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream()
        converterTask = Task { await Self.convert(captured, to: format, into: inputContinuation) }
        resultsTask = Task { [weak self] in
            await self?.consumeResults(of: module)
        }
        try await analyzer.start(inputSequence: inputs)
    }

    /// Converts captured buffers to the analyzer's format, in order, off the main actor. Ends the
    /// analyzer input once capture has stopped and the backlog is drained.
    @concurrent nonisolated static func convert(
        _ captured: AsyncStream<CapturedAudio>, to format: AVAudioFormat, into inputs: AsyncStream<AnalyzerInput>.Continuation
    ) async {
        var converter: AVAudioConverter?
        for await item in captured {
            let buffer = item.value
            // Built from the first buffer, and rebuilt if the input format changes (route change).
            if converter?.inputFormat != buffer.format {
                if let converter, let tail = flush(converter) { inputs.yield(AnalyzerInput(buffer: tail)) }
                converter = AVAudioConverter(from: buffer.format, to: format)
            }
            guard let converter, let output = convert(buffer, with: converter) else { continue }
            inputs.yield(AnalyzerInput(buffer: output))
        }
        // The resampler holds back ~60 ms until it is told the input ended: the end of the utterance.
        if let converter, let tail = flush(converter) { inputs.yield(AnalyzerInput(buffer: tail)) }
        inputs.finish()
    }

    private nonisolated static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let ratio = converter.outputFormat.sampleRate / buffer.format.sampleRate
        var consumed = false
        return run(converter, capacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 4096) { status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
    }

    /// Releases the frames the converter still holds. The converter can't take more input afterwards.
    private nonisolated static func flush(_ converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        run(converter, capacity: 8192) { status in
            status.pointee = .endOfStream
            return nil
        }
    }

    private nonisolated static func run(
        _ converter: AVAudioConverter, capacity: AVAudioFrameCount, input: @escaping (UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer?
    ) -> AVAudioPCMBuffer? {
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return nil }
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in input(status) }
        guard error == nil, output.frameLength > 0 else { return nil }
        return output
    }

    private func consumeResults(of module: any SpeechModule) async {
        do {
            if let transcriber = module as? SpeechTranscriber {
                for try await result in transcriber.results {
                    handle(text: String(result.text.characters), isFinal: result.isFinal)
                }
            } else if let transcriber = module as? DictationTranscriber {
                for try await result in transcriber.results {
                    handle(text: String(result.text.characters), isFinal: result.isFinal)
                }
            }
        } catch {
            Log.audio.error("Transcription results failed")
        }
    }

    private func handle(text: String, isFinal: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            if !trimmed.isEmpty { committed.append(trimmed) }
            lastVolatile = ""
            eventContinuation?.yield(.finalized(trimmed))
        } else {
            lastVolatile = trimmed
            eventContinuation?.yield(.volatile(trimmed))
        }
    }

    func applyHints(_ hints: [String]) async {
        guard let analyzer, !hints.isEmpty else { return }
        try? await analyzer.setContext(Self.context(hints))
    }

    private static func context(_ hints: [String]) -> AnalysisContext {
        let context = AnalysisContext()
        context.contextualStrings[.general] = hints
        return context
    }

    func stopCapture() {
        audio?.removeInputTap()
        captureContinuation?.finish()
        captureContinuation = nil
    }

    func finish() async -> String {
        stopCapture()
        // Stop can come while the recognizer is still being set up; the queued audio is
        // transcribed once it is ready.
        _ = try? await setupTask?.value
        if let analyzer {
            let resultsTask = resultsTask
            let finished = try? await withTimeout(Self.finalizeTimeout) {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                await resultsTask?.value
                return true
            }
            if finished == nil {
                Log.audio.info("Finalize timed out")
            }
        }
        var parts = committed
        if !lastVolatile.isEmpty { parts.append(lastVolatile) }
        let transcript = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        teardown()
        return transcript
    }

    func cancel() {
        stopCapture()
        setupTask?.cancel()
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        teardown()
    }

    private func teardown() {
        setupTask = nil
        converterTask?.cancel()
        converterTask = nil
        resultsTask?.cancel()
        resultsTask = nil
        eventContinuation?.finish()
        eventContinuation = nil
        analyzer = nil
    }
}

/// Speech-model install and locale reservation for the assistant language.
@Observable
final class SpeechAssets {
    enum Status: Equatable {
        case unknown
        case installing(progress: Double)
        case installed
        case unsupported
        case failed
    }

    private(set) var status: Status = .unknown
    /// The language `status` describes.
    private(set) var language: AssistantLanguage?
    @ObservationIgnored private var reservedLocale: Locale?
    @ObservationIgnored private var installTask: Task<Void, Never>?
    /// Bumped on every start and cancel, so a superseded install never writes `status`.
    @ObservationIgnored private var generation = 0

    var isReady: Bool { status == .installed }

    /// Installs (if needed) and reserves the assets. Safe to call repeatedly.
    /// An install in progress for another language is cancelled.
    func prepare(for language: AssistantLanguage) async {
        if let installTask, self.language == language {
            await installTask.value
            if status == .installed { return }
        }
        cancel()
        await startInstall(language).value
    }

    /// Starts preparing without waiting. A no-op while `language` is already installing or installed;
    /// an install in progress for another language is cancelled.
    func prepareInBackground(for language: AssistantLanguage) {
        if self.language == language, installTask != nil || status == .installed { return }
        cancel()
        startInstall(language)
    }

    /// Stops an install in progress and forgets its status.
    func cancel() {
        guard let installTask else { return }
        generation += 1
        installTask.cancel()
        self.installTask = nil
        status = .unknown
        language = nil
    }

    @discardableResult
    private func startInstall(_ language: AssistantLanguage) -> Task<Void, Never> {
        generation += 1
        let generation = generation
        self.language = language
        let task = Task { await self.install(language, generation: generation) }
        installTask = task
        return task
    }

    private func install(_ language: AssistantLanguage, generation: Int) async {
        let isCurrent = { [weak self] in self?.generation == generation }
        defer { if isCurrent() { installTask = nil } }
        do {
            let module = try await SpeechInput.makeModule(for: language)
            let locale = (module as? any LocaleDependentSpeechModule)?.selectedLocales.first ?? language.preferredRecognitionLocales[0]
            guard isCurrent() else { return }
            if let previous = reservedLocale, previous.identifier != locale.identifier {
                await AssetInventory.release(reservedLocale: previous)
            }
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                guard isCurrent() else { return }
                status = .installing(progress: 0)
                let progress = request.progress
                let monitor = Task { [weak self] in
                    while !Task.isCancelled {
                        if isCurrent() { self?.status = .installing(progress: progress.fractionCompleted) }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
                defer { monitor.cancel() }
                try await withTaskCancellationHandler {
                    try await request.downloadAndInstall()
                } onCancel: {
                    progress.cancel()
                }
            }
            guard isCurrent() else { return }
            _ = try? await AssetInventory.reserve(locale: locale)
            reservedLocale = locale
            status = .installed
        } catch SpeechInputError.unsupportedLocale {
            guard isCurrent() else { return }
            status = .unsupported
            Log.audio.error("No on-device speech module for \(language.rawValue, privacy: .public)")
        } catch {
            guard isCurrent() else {
                Log.audio.info("Speech asset install cancelled")
                return
            }
            status = .failed
            Log.audio.error("Speech asset install failed")
        }
    }
}
