import AVFoundation
import EventKit
import Foundation
import Observation
import os
import OkoKit
import Speech
import UIKit

/// Per-session objects, created at activation and released at session end.
final class SessionRuntime {
    let audio: SessionAudio
    let fallback = FallbackSpeaker()
    var conversation = Conversation()
    let toolContext: ToolContext
    let language: AssistantLanguage
    let voicePreset: String
    let shortcuts: [ChatShortcut]
    /// Samples of how the user writes, fixed for the session like the shortcuts.
    let writingSamples: [String]
    /// Active integrations and the default music app, fixed for the session.
    var integrations: IntegrationSnapshot { toolContext.integrations }
    /// True while the current turn came from a typed prompt: it then returns to typing, not listening.
    var turnWasTyped = false
    /// Disclosures of pending results; they become chips when those results are sent.
    var pendingDisclosures: [String: Disclosure] = [:]
    /// True while the session holds the audio exclusively, so other apps stay paused.
    var pausesOtherAudio: Bool
    /// Whether the apps paused at session start are told they may resume when it ends. Cleared once
    /// a music tool replaced or paused that music.
    var resumesOtherAudio = true

    init(
        toolContext: ToolContext, language: AssistantLanguage, voicePreset: String, writingSamples: [String] = [],
        audio: SessionAudio = SessionAudio(), otherAudio: MusicDuringSession = .duck
    ) {
        self.audio = audio
        pausesOtherAudio = otherAudio == .pause
        self.toolContext = toolContext
        self.language = language
        self.voicePreset = voicePreset
        let samples = WritingStyle.normalized(writingSamples)
        self.writingSamples = samples
        // Handles s1…sN are frozen for the session. A shortcut asks for the user's style only
        // while there are samples to imitate.
        shortcuts = toolContext.mappings.enumerated().map { index, mapping in
            ChatShortcut(
                handle: "s\(index + 1)", instruction: mapping.instruction, inputDescription: mapping.input?.description,
                useWritingStyle: !samples.isEmpty && mapping.input?.useWritingStyle == true
            )
        }
    }
}

/// The single session state machine. `@MainActor @Observable` singleton owned by the app.
@Observable
final class SessionController {
    static let initialSilence: Duration = .seconds(10)
    static let followUpSilence: Duration = .seconds(8)
    static let utteranceCap: Duration = .seconds(120)
    /// How long the mic keeps recording after Stop.
    static let trailingCapture: Duration = .milliseconds(500)
    static let undoWindow: TimeInterval = 6
    static let confirmationTimeout: Duration = .seconds(60)
    /// Kept short: iOS may suspend a backgrounded app soon after this.
    static let foregroundTimeout: Duration = .seconds(25)

    // MARK: Observable UI state

    private(set) var state: SessionState = .idle {
        didSet { if state.isListening != oldValue.isListening { updateLevelMeter() } }
    }
    /// Smoothed microphone level (0…1) while listening. Drives the eye and the background glow.
    private(set) var inputLevel: Double = 0
    var transcript: [TranscriptItem] = []
    private(set) var volatileText = ""
    var statusLine: String?
    private(set) var hint: String?
    private(set) var blocking: BlockingReason?
    var showMicPermissionScreen = false
    var composeRequest: MessageComposeRequest?
    /// Set when an activation needs onboarding (not signed in).
    var needsOnboarding = false

    var isSessionActive: Bool { runtime != nil }

    // MARK: Dependencies

    @ObservationIgnored let deps: AppDependencies
    @ObservationIgnored var runtime: SessionRuntime?
    @ObservationIgnored private var speechEventsTask: Task<Void, Never>?
    @ObservationIgnored private var silenceTask: Task<Void, Never>?
    @ObservationIgnored private var capTask: Task<Void, Never>?
    /// Finishes listening once nothing new has been heard for the user's delay (auto-finish).
    @ObservationIgnored private var endOfSpeechTask: Task<Void, Never>?
    /// The last recognized text that restarted `endOfSpeechTask`.
    @ObservationIgnored private var lastHeardText = ""
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    @ObservationIgnored private var levelTask: Task<Void, Never>?
    @ObservationIgnored var turnTask: Task<Void, Never>?
    /// Incremented on every interruption so stale turn continuations bail out.
    @ObservationIgnored var turnGeneration = 0
    @ObservationIgnored var segments: [ReplySpeechSegment] = []
    @ObservationIgnored var confirmationContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored var confirmationItemId: UUID?
    @ObservationIgnored var confirmationDeadline: ContinuousClock.Instant?
    @ObservationIgnored let foregroundWaiter = ForegroundWaiter()
    @ObservationIgnored var sheetContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored var callProgress: CallProgress?
    @ObservationIgnored var stateBeforeConfirmation: SessionState = .thinking
    @ObservationIgnored let liveActivity = LiveActivityPresenter()
    @ObservationIgnored var liveActivityResult: OkoSessionAttributes.ContentState?
    @ObservationIgnored private(set) var isInForeground = true
    /// True while `startSession` waits for the audio to come up.
    @ObservationIgnored private var audioStartInFlight = false
    /// Set by a tap while the audio is still coming up: the session is dropped once it is.
    @ObservationIgnored private var startCancelled = false
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?

    init(deps: AppDependencies) {
        self.deps = deps
        // A fresh process has no session, so any session Live Activity is left over from a killed one.
        liveActivity.endOrphans()
        // The audio session became inactive while a session runs (e.g. an incoming call
        // interrupted it): cancel the turn and end the session. Oko's own deactivation happens
        // after `runtime` is cleared, so it is ignored here. iOS 26 has no inactive notification,
        // so it ends the session when an interruption begins instead.
        if #available(iOS 27, *) {
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.endSessionAfterAudioInterruption() }
            }
        } else {
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard rawType.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began else { return }
                MainActor.assumeIsolated { self?.endSessionAfterAudioInterruption() }
            }
        }
    }

    private func endSessionAfterAudioInterruption() {
        guard runtime != nil else { return }
        endSession(playEarcon: false)
    }

    var strings: AssistantStrings { AssistantStrings(language: runtime?.language ?? deps.settings.assistantLanguage) }

    // MARK: Activation

    func handleActivation(source: ActivationSource) async {
        Log.session.info("Activation from \(source.rawValue, privacy: .public)")
        // The audio can take seconds to come up (Siri still holding it): a tap meanwhile cancels the
        // start, and another tap takes the cancel back.
        if audioStartInFlight {
            startCancelled.toggle()
            state = startCancelled ? .idle : .starting
            statusLine = nil
            return
        }
        guard state != .starting, canActivate() else { return }

        // Toggle semantics for an active session.
        if runtime != nil {
            switch state {
            case .listening: await stopListening()
            case .typing: await startListening(.initial)
            case .thinking, .responding, .runningTool: await interrupt()
            default: break // finalizing, awaiting confirmation/sheet, preparing: ignored
            }
            return
        }

        guard await prepareInput(), state != .starting else { return }
        await startSession(typing: false)
    }

    /// Keyboard button: type a prompt instead of speaking. Starts a session when none is active,
    /// or replaces follow-up listening in an active one.
    func startTyping() async {
        Log.session.info("Typing")
        guard !audioStartInFlight, state != .starting, canActivate() else { return }
        if runtime != nil {
            guard state.isListening else { return }
            cancelListening()
            state = .typing
            return
        }
        guard await prepareInput(), state != .starting else { return }
        await startSession(typing: true)
    }

    /// Sends a typed prompt as the user's turn.
    func submitTypedPrompt(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard runtime != nil, state == .typing, !prompt.isEmpty else { return }
        setState(.thinking)
        #if DEBUG
        startTurn(deps.config.isUITestMode ? FakeSpeechInput.transcript : prompt, typed: true)
        #else
        startTurn(prompt, typed: true)
        #endif
    }

    /// The typed prompt was dismissed without sending: the session ends, like a silence timeout.
    func cancelTyping() {
        guard state == .typing else { return }
        endSession(playEarcon: true)
    }

    /// Steps 1–3: signed in, not banned, App Attest usable.
    private func canActivate() -> Bool {
        // 1. Not signed in → onboarding.
        guard deps.auth.isSignedIn, deps.settings.onboardingCompleted else {
            needsOnboarding = true
            return false
        }
        // 2–3. Banned / unsupported.
        if deps.isBanned { blocking = .banned; return false }
        guard deps.attest.isUsable else { blocking = .unsupported; return false }
        return true
    }

    /// Steps 4–5: microphone permission and the speech model. Typed sessions need them too,
    /// because the session audio includes the microphone and follow-up turns listen.
    private func prepareInput() async -> Bool {
        // 4. Microphone permission.
        if !deps.config.isUITestMode {
            switch AVAudioApplication.shared.recordPermission {
            case .undetermined:
                guard await AVAudioApplication.requestRecordPermission() else {
                    showMicPermissionScreen = true
                    return false
                }
            case .denied:
                showMicPermissionScreen = true
                return false
            default:
                break
            }
            // 5. Speech model for the assistant language.
            if !deps.speechAssets.isReady {
                state = .preparing(progress: 0)
                let watcher = Task { [weak self] in
                    while !Task.isCancelled {
                        if let self, case .installing(let progress) = self.deps.speechAssets.status {
                            self.state = .preparing(progress: progress)
                        }
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
                await deps.speechAssets.prepare(for: deps.settings.assistantLanguage)
                watcher.cancel()
                state = .idle
                guard deps.speechAssets.isReady else {
                    transcript = [TranscriptItem(kind: .error(ErrorCard(message: strings.string("error.speech_unavailable"))))]
                    return false
                }
            }
        }
        return true
    }

    /// Live Activity button: listening → Stop (submit). Otherwise end the session.
    func toggleFromLiveActivity() async {
        if state.isListening {
            await stopListening()
        } else if runtime != nil {
            endSession(playEarcon: true)
        } else {
            liveActivity.endOrphans()
        }
    }

    /// Live Activity Confirm / Cancel. A tap on an outdated activity, or one that wakes a suspended
    /// Oko after the timeout, must not approve anything.
    func resolveConfirmationFromLiveActivity(id: String, approved: Bool) {
        guard let itemId = confirmationItemId, itemId.uuidString == id else { return }
        let inTime = confirmationDeadline.map { ContinuousClock.now < $0 } ?? false
        resolvePendingConfirmation(approved && inTime)
    }

    // MARK: Session lifecycle

    private func startSession(typing: Bool) async {
        // Show the activation right away; the audio engine takes a few hundred ms to come up.
        state = .starting
        startCancelled = false
        audioStartInFlight = true
        // Usually the audio is up long before this; if not, say what Oko is waiting for.
        let slowStartNotice = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.state == .starting else { return }
            self.statusLine = self.strings.string("status.waiting_for_audio")
        }
        defer { slowStartNotice.cancel() }
        let started: (audio: SessionAudio, otherAudio: MusicDuringSession)
        do {
            started = try await Self.startAudio(otherAudio: deps.settings.musicDuringSession)
            audioStartInFlight = false
        } catch {
            audioStartInFlight = false
            statusLine = nil
            state = .idle
            guard !startCancelled else { return }
            Log.audio.error("Audio session could not start")
            transcript = [TranscriptItem(kind: .error(ErrorCard(message: strings.string("error.mic_busy"))))]
            return
        }
        statusLine = nil
        let audio = started.audio
        // Cancelled while starting, or nobody can type in the background (see `sceneDidEnterBackground`).
        if startCancelled || (typing && !isInForeground) {
            Task.detached {
                audio.stop()
                AudioSessionManager.deactivate()
            }
            state = .idle
            return
        }

        let settings = deps.settings
        let language = settings.assistantLanguage
        let context = ToolContext(
            settings: settings, mappings: deps.mappings.mappings, integrations: IntegrationSnapshot.current(settings),
            eventStore: deps.eventStore, lockMonitor: deps.lockMonitor, alarms: deps.alarms, shortcutRunner: deps.shortcutRunner
        )
        let voicePreset = settings.effectiveVoicePreset(for: language, catalog: deps.voiceCatalog)
        let runtime = SessionRuntime(
            toolContext: context, language: language, voicePreset: voicePreset, writingSamples: settings.effectiveWritingSamples,
            audio: audio, otherAudio: started.otherAudio
        )
        context.presenter = self
        // A route change the engine could not recover from (it already retried).
        audio.onFailure = { [weak self, weak runtime] in
            guard let self, let runtime, self.runtime === runtime else { return }
            self.appendError(self.strings.string("error.mic_busy"))
            self.endSession(playEarcon: false)
        }
        self.runtime = runtime
        transcript = []
        hint = nil
        statusLine = nil
        blocking = nil
        liveActivityResult = nil

        UIApplication.shared.isIdleTimerDisabled = true
        liveActivity.start(phase: .listening, accentTheme: deps.settings.accentTheme)
        if typing {
            state = .typing
        } else {
            await startListening(.initial)
        }
    }

    /// Activates the audio session, then builds and starts the engine. All of it blocks for a
    /// noticeable time on a device, so none of it runs on the main actor.
    @concurrent nonisolated private static func startAudio(
        otherAudio: MusicDuringSession
    ) async throws -> (audio: SessionAudio, otherAudio: MusicDuringSession) {
        let applied = try await AudioSessionManager.activate(otherAudio: otherAudio)
        let audio = SessionAudio()
        do {
            try audio.start()
        } catch {
            AudioSessionManager.deactivate()
            throw error
        }
        return (audio, applied)
    }

    /// Ends the session and cleans up.
    func endSession(playEarcon: Bool) {
        guard let runtime else { return }
        Log.session.info("Session end")
        turnGeneration += 1
        turnTask?.cancel()
        turnTask = nil
        cancelTimers()
        speechEventsTask?.cancel()
        speechEventsTask = nil
        deps.speechInput.cancel()
        for segment in segments { segment.cancel() }
        segments = []
        resolvePendingConfirmation(false)
        foregroundWaiter.cancel()
        sheetContinuation?.resume()
        sheetContinuation = nil
        if ShortcutRunCoordinator.shared.isRunning { ShortcutRunCoordinator.shared.cancel() }

        if playEarcon {
            runtime.audio.play(.sessionEnd)
        }
        let audio = runtime.audio
        let resumesOtherAudio = runtime.resumesOtherAudio
        Task {
            // Let the earcon finish before tearing the engine down.
            if playEarcon { try? await Task.sleep(for: .milliseconds(450)) }
            audio.stop()
            AudioSessionManager.deactivate(notifyOthers: resumesOtherAudio)
        }
        liveActivity.end(result: liveActivityResult, inForeground: isInForeground)
        runtime.toolContext.invalidate()
        runtime.conversation.reset()
        self.runtime = nil
        volatileText = ""
        statusLine = nil
        composeRequest = nil
        // Undo buttons disappear; the transcript stays visible until the next session or background.
        for index in transcript.indices {
            if case .action(var card) = transcript[index].kind {
                card.undo = nil
                card.undoDeadline = nil
                transcript[index].kind = .action(card)
            }
        }
        UIApplication.shared.isIdleTimerDisabled = false
        state = .idle
    }

    /// Samples the microphone level at 30 Hz while listening.
    private func updateLevelMeter() {
        levelTask?.cancel()
        levelTask = nil
        guard state.isListening else {
            inputLevel = 0
            return
        }
        levelTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let raw = deps.config.isUITestMode ? Self.demoLevel() : Double(runtime?.audio.inputLevel ?? 0)
                // Fast attack, slow release.
                inputLevel += (raw - inputLevel) * (raw > inputLevel ? 0.6 : 0.15)
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    /// A speech-like level for demo mode, which has no microphone input.
    private static func demoLevel() -> Double {
        let t = Date.now.timeIntervalSinceReferenceDate
        return max(0, sin(t * 7) * sin(t * 2.3)) * 0.9
    }

    // MARK: Scene phase

    func sceneDidBecomeActive() {
        isInForeground = true
        if runtime != nil { UIApplication.shared.isIdleTimerDisabled = true }
        foregroundWaiter.arrived()
    }

    func sceneDidEnterBackground() {
        isInForeground = false
        UIApplication.shared.isIdleTimerDisabled = false
        // Nobody can type in the background; don't keep an idle session alive there.
        if state == .typing { endSession(playEarcon: false) }
        if runtime != nil, deps.settings.expandIslandInBackground {
            liveActivity.expand()
        }
        if runtime == nil {
            // On-screen transcript, cards and chips are discarded in the background.
            transcript = []
            hint = nil
        }
    }

    // MARK: Listening

    func startListening(_ mode: ListeningMode) async {
        guard let runtime else { return }
        volatileText = ""
        lastHeardText = ""
        statusLine = nil
        runtime.audio.play(.listenStart)
        state = .listening(mode)
        updateLiveActivity(.init(phase: .listening))

        let hints = deps.recognitionHints.fresh ?? []
        do {
            let events = try await deps.speechInput.start(language: runtime.language, hints: hints, audio: runtime.audio)
            guard self.runtime === runtime, state.isListening else { return }
            speechEventsTask = Task { [weak self] in
                for await event in events {
                    self?.handleSpeech(event)
                }
            }
        } catch {
            Log.audio.error("Speech input could not start")
            appendError(strings.string("error.speech_unavailable"))
            endSession(playEarcon: false)
            return
        }

        // Build hints in the background if the cache is stale; apply when ready.
        if deps.recognitionHints.fresh == nil {
            Task { [weak self] in
                guard let self else { return }
                let built = await self.deps.recognitionHints.build(mappings: self.deps.mappings.mappings, eventStore: self.deps.eventStore, settings: self.deps.settings)
                if self.state.isListening { await self.deps.speechInput.applyHints(built) }
            }
        }

        startSilenceTimer(mode == .initial ? Self.initialSilence : Self.followUpSilence)
    }

    private func handleSpeech(_ event: SpeechInputEvent) {
        guard state.isListening else { return }
        switch event {
        case .volatile(let text):
            volatileText = text
            if !text.isEmpty { speechDetected(text) }
        case .finalized(let text):
            if !text.isEmpty { speechDetected(text) }
        }
    }

    private func speechDetected(_ text: String) {
        if silenceTask != nil {
            silenceTask?.cancel()
            silenceTask = nil
            capTask = Task { [weak self] in
                try? await Task.sleep(for: Self.utteranceCap)
                guard !Task.isCancelled, let self else { return }
                // Cleared first: `stopListening` cancels the timers, and a cancelled task would cut
                // its trailing capture and finalization short.
                self.capTask = nil
                await self.stopListening()
            }
        }
        // A finalized result usually repeats the last volatile text; only new words count.
        guard text != lastHeardText else { return }
        lastHeardText = text
        restartEndOfSpeechTimer()
    }

    private func restartEndOfSpeechTimer() {
        endOfSpeechTask?.cancel()
        endOfSpeechTask = nil
        guard deps.settings.autoFinishListening else { return }
        let delay = Duration.seconds(SettingsStore.clampedAutoFinishDelay(deps.settings.autoFinishDelay))
        endOfSpeechTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.state.isListening else { return }
            Log.session.info("No new speech; finishing automatically")
            self.endOfSpeechTask = nil
            // The user has been quiet for seconds, so there is no last syllable to wait for.
            await self.stopListening(trailingCapture: false)
        }
    }

    private func startSilenceTimer(_ duration: Duration) {
        silenceTask?.cancel()
        silenceTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.state.isListening else { return }
            Log.session.info("Silence timeout")
            self.endSession(playEarcon: true)
        }
    }

    /// Drops the current utterance without submitting it.
    private func cancelListening() {
        cancelTimers()
        speechEventsTask?.cancel()
        speechEventsTask = nil
        deps.speechInput.cancel()
        volatileText = ""
    }

    private func cancelTimers() {
        silenceTask?.cancel()
        silenceTask = nil
        capTask?.cancel()
        capTask = nil
        endOfSpeechTask?.cancel()
        endOfSpeechTask = nil
    }

    /// Stop: finalize the utterance and submit it. Before any speech, Stop ends the session instead.
    /// `trailingCapture` keeps the mic on a moment longer; auto-finish skips it.
    func stopListening(trailingCapture: Bool = true) async {
        guard let runtime, state.isListening else { return }
        // The silence timer runs until the first speech is detected.
        if silenceTask != nil, volatileText.isEmpty {
            endSession(playEarcon: true)
            return
        }
        cancelTimers()
        state = .finalizing
        // Keep recording a moment: Stop is often pressed while the last syllable is still being
        // spoken. The earcon waits until the mic is off, or it would be transcribed too.
        if trailingCapture { try? await Task.sleep(for: Self.trailingCapture) }
        guard self.runtime === runtime, state == .finalizing else { return }
        deps.speechInput.stopCapture()
        runtime.audio.play(.listenStop)
        let transcriptText = await deps.speechInput.finish()
        speechEventsTask?.cancel()
        speechEventsTask = nil
        guard self.runtime === runtime else { return }
        volatileText = ""
        if transcriptText.isEmpty {
            showHint(strings.string("hint.didnt_catch"))
            await startListening(.followUp)
            return
        }
        startTurn(transcriptText)
    }

    private func showHint(_ text: String) {
        hint = text
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.hint = nil
        }
    }

    // MARK: Interruption

    func interrupt() async {
        guard runtime != nil, state.isInTurn else { return }
        Log.session.info("Interrupt")
        abandonTurn()
        await startListening(.initial)
    }

    /// Cancels the running turn and truncates the call in progress (see `applyAbandonedCall`).
    func abandonTurn() {
        turnGeneration += 1
        turnTask?.cancel()
        turnTask = nil
        foregroundWaiter.cancel()
        for segment in segments { segment.cancel() }
        segments = []
        applyAbandonedCall()
        finishStreamingText()
        statusLine = nil
    }

    // MARK: Transcript helpers

    func append(_ kind: TranscriptItem.Kind) {
        transcript.append(TranscriptItem(kind: kind))
    }

    func appendError(_ message: String, action: ErrorCard.Action? = nil) {
        append(.error(ErrorCard(message: message, action: action)))
    }

    func finishStreamingText() {
        for index in transcript.indices {
            if case .assistant(let text, true) = transcript[index].kind {
                transcript[index].kind = .assistant(text, streaming: false)
            } else if case .thinking(let text, true) = transcript[index].kind {
                transcript[index].kind = .thinking(text, streaming: false)
            }
        }
        removeEmptyThinking()
    }

    /// A thinking block can finish without any summary; there is nothing to show for it.
    func removeEmptyThinking() {
        transcript.removeAll { $0.kind == .thinking("", streaming: false) }
    }

    func setState(_ newState: SessionState) {
        state = newState
        switch newState {
        case .thinking, .responding:
            updateLiveActivity(.init(phase: .thinking))
        case .runningTool(let label):
            updateLiveActivity(.init(phase: .action, label: label))
        default:
            break
        }
    }

    /// iOS collapses an expanded island after a few seconds, so in the background each new step expands it again.
    private func updateLiveActivity(_ activityState: OkoSessionAttributes.ContentState) {
        liveActivity.update(activityState, expanding: !isInForeground && deps.settings.expandIslandInBackground)
    }

    func setStatus(_ text: String?) {
        statusLine = text
    }

    func updateItem(_ id: UUID, _ transform: (inout TranscriptItem.Kind) -> Void) {
        guard let index = transcript.firstIndex(where: { $0.id == id }) else { return }
        transform(&transcript[index].kind)
    }

    // MARK: Undo

    func performUndo(itemId: UUID) async {
        guard let runtime,
              let index = transcript.firstIndex(where: { $0.id == itemId }),
              case .action(var card) = transcript[index].kind,
              let undo = card.undo, let deadline = card.undoDeadline, deadline > Date()
        else { return }
        let succeeded = await UndoPerformer.perform(undo, context: runtime.toolContext)
        guard succeeded, self.runtime === runtime else { return }
        let rewritten = runtime.conversation.updatePendingResult(toolUseId: card.toolUseId) { json in
            var object = json.objectValue ?? [:]
            object["undone_by_user"] = true
            return .object(object)
        }
        if !rewritten {
            runtime.conversation.pendingNotes.append("[Oko note: the user tapped Undo on \"\(card.text)\"]")
        }
        card.state = .undone
        card.text = strings.string("card.undone")
        card.undo = nil
        card.undoDeadline = nil
        if let current = transcript.firstIndex(where: { $0.id == itemId }) {
            transcript[current].kind = .action(card)
        }
        runtime.audio.play(.cancelled)
        // AlarmKit reports its own changes; the notification fallback does not.
        if case .notification = undo { Task { await deps.alarmBoard.refresh() } }
    }

    // MARK: Confirmation cards

    func resolveConfirmation(itemId: UUID, approved: Bool) {
        guard itemId == confirmationItemId else { return }
        resolvePendingConfirmation(approved)
    }

    func resolvePendingConfirmation(_ approved: Bool) {
        if let id = confirmationItemId {
            updateItem(id) { kind in
                if case .confirmation(let request, nil) = kind { kind = .confirmation(request, resolved: approved) }
            }
        }
        confirmationItemId = nil
        let continuation = confirmationContinuation
        confirmationContinuation = nil
        continuation?.resume(returning: approved)
    }

    // MARK: Message compose

    func composeFinished(_ request: MessageComposeRequest, delivery: MessageComposeRequest.Delivery) {
        composeRequest = nil
        if let runtime {
            let key = delivery == .sent ? "tool.compose_message.sent" : "tool.compose_message.not_sent"
            for index in transcript.indices {
                if case .action(var card) = transcript[index].kind, card.toolUseId == request.toolUseId {
                    card.text = strings.string(key)
                    transcript[index].kind = .action(card)
                }
            }
            runtime.conversation.updatePendingResult(toolUseId: request.toolUseId) { json in
                var object = json.objectValue ?? [:]
                object["delivery"] = .string(delivery.rawValue)
                return .object(object)
            }
        }
        let continuation = sheetContinuation
        sheetContinuation = nil
        continuation?.resume()
    }

    // MARK: Banned / sign-out hooks

    func handleBanned() {
        deps.isBanned = true
        endSession(playEarcon: false)
        blocking = .banned
    }

    /// Clears the blocking screen state on sign-out or a fresh launch.
    func resetBlocking() {
        blocking = nil
    }
}

extension SessionController: ToolPresenting {
    func showProgress(_ label: String) {
        statusLine = label
        setState(.runningTool(label: label))
    }

    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        guard runtime != nil else { return false }
        stateBeforeConfirmation = state
        let item = TranscriptItem(kind: .confirmation(request, resolved: nil))
        transcript.append(item)
        confirmationItemId = item.id
        statusLine = nil
        runtime?.audio.play(.attention)
        setState(.awaitingConfirmation)
        liveActivity.update(.init(phase: .action, label: request.title, confirmation: .init(
            id: item.id.uuidString, detail: request.lines.joined(separator: " · "),
            confirmTitle: request.confirmTitle, destructive: request.destructive
        )))
        if !isInForeground { liveActivity.expand() }
        confirmationDeadline = .now + Self.confirmationTimeout
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.confirmationTimeout)
            guard !Task.isCancelled, let self, self.confirmationItemId == item.id else { return }
            self.resolvePendingConfirmation(false)
        }
        let approved = await withCheckedContinuation { confirmationContinuation = $0 }
        timeout.cancel()
        if runtime != nil, state == .awaitingConfirmation { setState(stateBeforeConfirmation) }
        return approved
    }

    var canConfirmOffScreen: Bool { liveActivity.isRunning }

    func waitForForeground() async -> Bool {
        // Without a Live Activity there's nothing to tap, so fail now and let the reply say it.
        guard let runtime, liveActivity.isRunning else { return false }
        let previousState = state
        let previousStatus = statusLine
        let label = strings.string("la.tap_to_continue")
        statusLine = label
        state = .runningTool(label: label)
        liveActivity.update(.init(phase: .action, label: label))
        liveActivity.expand()
        runtime.audio.play(.attention)
        let arrived = await foregroundWaiter.wait(timeout: Self.foregroundTimeout)
        if arrived {
            statusLine = previousStatus
            setState(previousState)
        }
        return arrived
    }

    func presentMessageCompose(_ request: MessageComposeRequest) -> Bool {
        guard runtime != nil, isInForeground else { return false }
        composeRequest = request
        return true
    }

    func playEarcon(_ earcon: Earcon) {
        runtime?.audio.play(earcon)
    }

    func musicWillChange(startsPlayback: Bool) async {
        guard let runtime else { return }
        // The music Oko paused was replaced, or paused on request: leave it paused at the end.
        runtime.resumesOtherAudio = false
        guard startsPlayback, runtime.pausesOtherAudio else { return }
        runtime.pausesOtherAudio = false
        await AudioSessionManager.allowOtherAudio()
    }
}
