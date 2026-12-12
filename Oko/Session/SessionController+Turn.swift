import EventKit
import Foundation
import os
import OkoKit
import UIKit
import UserNotifications

/// What one model call has produced so far (for truncation on interruption).
struct CallProgress {
    var texts: [Int: String] = [:]
    /// Completed tool_use blocks by stream index.
    var toolUses: [Int: ToolUseBlock] = [:]
    var outcomes: [String: ToolOutcome] = [:]

    var hasExecutedTools: Bool { !outcomes.isEmpty }

    /// The assistant message truncated to text + completed tool_use blocks.
    var truncatedMessage: ChatMessage {
        var content: [ContentBlock] = []
        let indices = Set(texts.keys).union(toolUses.keys).sorted()
        for index in indices {
            if let text = texts[index], !text.isEmpty { content.append(.text(text)) }
            if let use = toolUses[index] { content.append(.toolUse(use)) }
        }
        return ChatMessage(role: .assistant, content: content)
    }
}

/// Turn failures that are not plain relay errors.
enum TurnFailure: Error {
    case upstream(overloaded: Bool)
    case incompleteStream
}

extension SessionController {
    func startTurn(_ text: String, typed: Bool = false) {
        runtime?.turnWasTyped = typed
        let generation = turnGeneration
        turnTask = Task { [weak self] in
            await self?.runTurn(text, generation: generation)
        }
    }

    private func isCurrent(_ generation: Int, _ runtime: SessionRuntime) -> Bool {
        generation == turnGeneration && self.runtime === runtime && !Task.isCancelled
    }

    /// One turn: one or more model calls and tool executions.
    private func runTurn(_ text: String, generation: Int) async {
        guard let runtime else { return }
        let background = BackgroundTask(name: "oko.turn")
        defer { background.end() }

        // Pending results of the previous turn are sent with this message → their chips belong here.
        let carried = runtime.conversation.pendingToolResults.compactMap { runtime.pendingDisclosures[$0.toolUseId] }
        runtime.pendingDisclosures = [:]
        markCardsSent(runtime.conversation.pendingToolResults.map(\.toolUseId))
        runtime.conversation.appendUserUtterance(text)
        append(.user(text))
        var chipsItem: UUID?
        func addChips(_ disclosures: [Disclosure]) {
            guard !disclosures.isEmpty else { return }
            if let chipsItem {
                updateItem(chipsItem) { kind in
                    if case .shared(let existing) = kind { kind = .shared(existing + disclosures) }
                }
            } else {
                let item = TranscriptItem(kind: .shared(disclosures))
                transcript.append(item)
                chipsItem = item.id
            }
        }
        addChips(carried)

        // The context stays fixed for the whole turn: it is part of the system prompt, and a change
        // there would invalidate the thinking blocks sent back with tool results.
        let now = Date()
        var modelCalls = 0
        var endsSession = false
        var firstReplySentence: String?
        var localConfirmations: [String] = []

        while true {
            modelCalls += 1
            setState(.thinking)
            statusLine = nil
            let body = ChatPrompt.requestBody(
                language: runtime.language.rawValue,
                now: now,
                voicePreset: runtime.voicePreset,
                shortcuts: runtime.shortcuts,
                integrations: runtime.integrations.integrationNames,
                musicProvider: runtime.integrations.contextMusicProvider,
                writingSamples: runtime.writingSamples,
                messages: runtime.conversation.requestMessages()
            )

            let segment = makeSpeechSegment(runtime)
            if let segment { segments.append(segment) }
            let stream = deps.chat.stream(body) { [weak segment] in
                Task { @MainActor in segment?.open() }
            }
            callProgress = CallProgress()
            var assistantItems: [Int: UUID] = [:]
            // `{{shown|spoken}}` markers per text block: the transcript gets the shown part, the
            // voice the spoken part. History (`callProgress`, `appendAssistant`) keeps the raw text.
            var markup: [Int: SpeechMarkupSplitter] = [:]
            func showAndSpeak(_ index: Int, _ output: SpeechMarkupSplitter.Output) {
                if !output.display.isEmpty, let id = assistantItems[index] {
                    updateItem(id) { kind in
                        if case .assistant(let existing, _) = kind { kind = .assistant(existing + output.display, streaming: true) }
                    }
                }
                if !output.spoken.isEmpty { segment?.add(output.spoken) }
            }
            var completed: ChatMessage?
            var unexecuted: [ToolUseBlock] = []

            do {
                for try await event in stream {
                    guard isCurrent(generation, runtime) else { return }
                    switch event {
                    case .textStart(let index):
                        let item = TranscriptItem(kind: .assistant("", streaming: true))
                        transcript.append(item)
                        assistantItems[index] = item.id
                    case .thinkingStart(let index):
                        let item = TranscriptItem(kind: .thinking("", streaming: true))
                        transcript.append(item)
                        assistantItems[index] = item.id
                    case .thinkingDelta(let index, let delta):
                        if let id = assistantItems[index] {
                            updateItem(id) { kind in
                                if case .thinking(let existing, _) = kind { kind = .thinking(existing + delta, streaming: true) }
                            }
                        }
                    case .thinkingEnd(let index):
                        if let id = assistantItems[index] {
                            updateItem(id) { kind in
                                if case .thinking(let existing, _) = kind { kind = .thinking(existing, streaming: false) }
                            }
                            removeEmptyThinking()
                        }
                    case .textDelta(let index, let delta):
                        callProgress?.texts[index, default: ""] += delta
                        showAndSpeak(index, markup[index, default: SpeechMarkupSplitter()].append(delta))
                        if state == .thinking { setState(.responding) }
                    case .toolUseReady(let index, let block, let valid):
                        callProgress?.toolUses[index] = block
                        guard modelCalls < Routing.maxModelCallsPerTurn else {
                            // 4th call still ends in tool_use: execute nothing more.
                            unexecuted.append(block)
                            continue
                        }
                        let outcome = await deps.router.execute(block, inputValid: valid, context: runtime.toolContext)
                        guard isCurrent(generation, runtime) else { return }
                        callProgress?.outcomes[block.id] = outcome
                        statusLine = nil
                        if outcome.errorCode == .requiresForeground, !isInForeground {
                            liveActivityResult = .init(phase: .result, result: strings.string("la.open_oko"), resultKind: .info)
                        }
                        if let confirmation = showCardIfLocal(outcome) { localConfirmations.append(confirmation) }
                        setState(callProgress?.texts.isEmpty == false ? .responding : .thinking)
                        if outcome.awaitsDelivery {
                            // Follow-up waits until the compose sheet is dismissed.
                            setState(.awaitingSheet)
                        }
                    case .messageStop(let message, _):
                        completed = message
                        for index in markup.keys.sorted() {
                            showAndSpeak(index, markup[index]!.flush())
                        }
                        let malformed = markup.values.reduce(0) { $0 + $1.malformedCount }
                        let unmarkedDigits = markup.values.reduce(0) { $0 + $1.unmarkedDigitCount }
                        if malformed > 0 || unmarkedDigits > 0 {
                            Log.session.notice("Speech markup malformed=\(malformed, privacy: .public) unmarkedDigits=\(unmarkedDigits, privacy: .public)")
                        }
                        segment?.finishText()
                    case .error(let type, _):
                        throw TurnFailure.upstream(overloaded: type == "overloaded_error")
                    case .messageStart, .toolUseStart, .messageDelta:
                        break
                    }
                }
                guard isCurrent(generation, runtime) else { return }
                guard let completed else { throw TurnFailure.incompleteStream }

                finishStreamingText()
                runtime.conversation.appendAssistant(completed)
                let progress = callProgress ?? CallProgress()
                callProgress = nil
                if firstReplySentence == nil, let text = completed.content.first(where: \.isText), case .text(let reply) = text {
                    firstReplySentence = Self.firstSentence(SpeechMarkup.displayText(reply))
                }

                let uses = completed.content.compactMap(\.toolUse)
                if uses.isEmpty { break }

                if !unexecuted.isEmpty {
                    // Safety limit reached.
                    runtime.conversation.pendingToolResults += uses.map { use in
                        progress.outcomes[use.id]?.resultBlock ?? ToolOutcome.aborted(toolUseId: use.id, tool: ToolName(rawValue: use.name)).resultBlock
                    }
                    failTurn(message: strings.string("error.turn_limit"))
                    await finishTurn(runtime: runtime, generation: generation, endsSession: false)
                    return
                }

                let outcomes = uses.map { use in
                    progress.outcomes[use.id] ?? ToolOutcome.aborted(toolUseId: use.id, tool: ToolName(rawValue: use.name))
                }
                let routes = outcomes.map { outcome in
                    Routing.route(behavior: deps.router.behavior(of: outcome.toolName?.rawValue ?? ""), ok: outcome.ok, needsModel: outcome.needsModel, userDeclined: outcome.userDeclined)
                }

                if Routing.needsModelCall(routes) {
                    // All results of this message (local ones included) go to the next call.
                    runtime.conversation.appendToolResults(outcomes.map(\.resultBlock))
                    addChips(outcomes.compactMap(\.disclosure))
                    markCardsSent(outcomes.map(\.toolUseId))
                    continue
                }

                // Every outcome is local: the turn ends without a second model call.
                runtime.conversation.pendingToolResults += outcomes.map(\.resultBlock)
                for outcome in outcomes {
                    if let disclosure = outcome.disclosure { runtime.pendingDisclosures[outcome.toolUseId] = disclosure }
                }
                endsSession = outcomes.contains { $0.ok && $0.endsSession }
                let allDeclined = outcomes.allSatisfy(\.userDeclined)
                runtime.audio.play(allDeclined ? .cancelled : .success)
                liveActivityResult = localResultState(localConfirmations, allDeclined: allDeclined)
                break
            } catch {
                guard isCurrent(generation, runtime) else { return }
                applyAbandonedCall()
                handleTurnError(error)
                await finishTurn(runtime: runtime, generation: generation, endsSession: false, failed: true)
                return
            }
        }

        if liveActivityResult == nil, let firstReplySentence {
            liveActivityResult = .init(phase: .result, result: firstReplySentence, resultKind: .info)
        }
        await finishTurn(runtime: runtime, generation: generation, endsSession: endsSession)
    }

    /// Waits for speech and sheets, then follow-up listening or session end.
    private func finishTurn(runtime: SessionRuntime, generation: Int, endsSession: Bool, failed: Bool = false) async {
        finishStreamingText()
        statusLine = nil
        for segment in segments { await segment.waitUntilFinished() }
        segments = []
        guard isCurrent(generation, runtime) else { return }
        if composeRequest != nil {
            setState(.awaitingSheet)
            await withCheckedContinuation { sheetContinuation = $0 }
            guard isCurrent(generation, runtime) else { return }
        }
        turnTask = nil
        if endsSession {
            // play_music / start_call: no follow-up listening, no session-end earcon.
            endSession(playEarcon: false)
        } else if isInForeground {
            if runtime.turnWasTyped {
                // A typed prompt is answered with the text field again; the mic stays off.
                setState(.typing)
            } else {
                await startListening(.followUp)
            }
        } else {
            // A turn completed in the background ends the session (Assumption A20).
            endSession(playEarcon: false)
        }
    }

    // MARK: Cards

    /// Shows the local card for an outcome when it routes locally. Returns its confirmation text.
    private func showCardIfLocal(_ outcome: ToolOutcome) -> String? {
        let behavior = deps.router.behavior(of: outcome.toolName?.rawValue ?? "")
        let route = Routing.route(behavior: behavior, ok: outcome.ok, needsModel: outcome.needsModel, userDeclined: outcome.userDeclined)
        guard route == .local else { return nil }
        if outcome.userDeclined {
            let text = strings.string("card.cancelled")
            append(.action(ActionCard(toolUseId: outcome.toolUseId, icon: .cancelled, text: text, state: .cancelled)))
            return text
        }
        guard let confirmation = outcome.confirmation else { return nil }
        let metadata = outcome.toolName.flatMap { deps.router.contract.metadata(for: $0) }
        let undo = (metadata?.undo == true) ? outcome.undo : nil
        append(.action(ActionCard(
            toolUseId: outcome.toolUseId, icon: .forTool(outcome.toolName), text: confirmation,
            undo: undo, undoDeadline: undo == nil ? nil : Date().addingTimeInterval(Self.undoWindow)
        )))
        return confirmation
    }

    private func markCardsSent(_ toolUseIds: [String]) {
        let ids = Set(toolUseIds)
        for index in transcript.indices {
            if case .action(var card) = transcript[index].kind, ids.contains(card.toolUseId) {
                card.sentToModel = true
                transcript[index].kind = .action(card)
            }
        }
    }

    private func localResultState(_ confirmations: [String], allDeclined: Bool) -> OkoSessionAttributes.ContentState {
        guard let first = confirmations.first else {
            return .init(phase: .result, result: strings.string("card.cancelled"), resultKind: .info)
        }
        let text = confirmations.count > 1 ? "\(first) +\(confirmations.count - 1)" : first
        return .init(phase: .result, result: text, resultKind: allDeclined ? .info : .success)
    }

    static func firstSentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.firstRange(of: /[.!?…](\s|$)/) {
            return String(trimmed[..<range.upperBound]).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    // MARK: Failures

    private func failTurn(message: String) {
        appendError(message)
        runtime?.audio.play(.failure)
        liveActivityResult = .init(phase: .result, result: message, resultKind: .failure)
    }

    private func handleTurnError(_ error: Error) {
        Log.session.error("Turn failed")
        for segment in segments { segment.cancel() }
        switch error {
        case TurnFailure.upstream(let overloaded):
            failTurn(message: strings.string(overloaded ? "error.upstream_overloaded" : "error.upstream"))
        case TurnFailure.incompleteStream:
            failTurn(message: strings.string("error.upstream"))
        default:
            let relay = RelayError.from(error)
            switch relay {
            case .relay(.banned, _):
                handleBanned()
            case .notSignedIn, .relay(.unauthenticated, _):
                endSession(playEarcon: false)
                deps.auth.signOut(wipe: false)
            case .attestationUnsupported:
                endSession(playEarcon: false)
            default:
                failTurn(message: strings.string(relay.userMessageKey))
            }
        }
    }

    /// Truncates the call in progress (interruption or mid-stream failure): drops it if no tool ran,
    /// otherwise keeps the completed tool calls and queues their results as pending.
    func applyAbandonedCall() {
        guard let runtime, let progress = callProgress else { return }
        callProgress = nil
        guard progress.hasExecutedTools else {
            // Discard the partial assistant message; the user message stays and the next
            // utterance is merged into it.
            return
        }
        let truncated = progress.truncatedMessage
        runtime.conversation.appendAssistant(truncated)
        runtime.conversation.pendingToolResults += truncated.content.compactMap(\.toolUse).map { use in
            progress.outcomes[use.id]?.resultBlock ?? ToolOutcome.aborted(toolUseId: use.id, tool: ToolName(rawValue: use.name)).resultBlock
        }
        for outcome in progress.outcomes.values {
            if let disclosure = outcome.disclosure { runtime.pendingDisclosures[outcome.toolUseId] = disclosure }
        }
    }

    // MARK: Speech

    private func makeSpeechSegment(_ runtime: SessionRuntime) -> ReplySpeechSegment? {
        guard deps.settings.spokenReplies else { return nil }
        let locale = runtime.language.preferredRecognitionLocales.first ?? runtime.language.formattingLocale
        return ReplySpeechSegment(
            audio: runtime.audio, fallback: runtime.fallback, locale: locale,
            connection: deps.tts.makeConnection(voice: runtime.voicePreset, language: runtime.language.rawValue)
        )
    }
}

/// Local Undo without any relay or model call.
enum UndoPerformer {
    static func perform(_ undo: UndoAction, context: ToolContext) async -> Bool {
        switch undo {
        case .alarm(let id):
            do {
                try context.alarms.cancel(id: id)
                return true
            } catch {
                return false
            }
        case .notification(let identifier):
            for request in await NotificationAlarmFallback.pending() where request.identifier.hasPrefix(identifier) {
                NotificationAlarmFallback.remove(request.identifier)
            }
            return true
        case .event(let identifier):
            guard let event = context.eventStore.event(withIdentifier: identifier) else { return false }
            return (try? context.eventStore.remove(event, span: .thisEvent, commit: true)) != nil
        case .reminder(let identifier):
            guard let reminder = context.eventStore.calendarItem(withIdentifier: identifier) as? EKReminder else { return false }
            return (try? context.eventStore.remove(reminder, commit: true)) != nil
        }
    }
}
