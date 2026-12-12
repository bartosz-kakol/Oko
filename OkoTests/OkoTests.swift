//
//  OkoTests.swift
//  OkoTests
//
//  Created by Bartosz Kąkol on 29/10/2026.
//

import AVFoundation
import EventKit
import Foundation
import Speech
import Testing
import OkoKit
@testable import Oko

@MainActor
private func makeContext(mappings: [ShortcutMapping] = [], integrations: IntegrationSnapshot = .none) -> ToolContext {
    ToolContext(
        settings: SettingsStore(defaults: UserDefaults(suiteName: "oko.tests.\(UUID().uuidString)")!, uiTestMode: true),
        mappings: mappings, integrations: integrations, eventStore: EKEventStore(), lockMonitor: LockStateMonitor(),
        alarms: FakeAlarmScheduler(), shortcutRunner: ShortcutRunner(scheme: "oko")
    )
}

private func call(_ name: ToolName, _ input: JSONValue) -> ToolCall {
    ToolCall(id: "toolu_test", name: name.rawValue, input: input)
}

@MainActor
@Suite("ToolContract ↔ executors")
struct ToolContractExecutorTests {
    @Test func everyContractToolHasAnExecutor() {
        let router = ToolRouter.standard(alarms: FakeAlarmScheduler())
        #expect(router.registeredNames == Set(ToolContract.bundled.tools.map(\.name)))
        #expect(router.registeredNames == Set(ToolName.allCases))
    }

    @Test func toolCatalogIsBundledInTheApp() {
        let integrationTools = ToolContract.bundled.tools.filter { $0.integration != nil }.count
        #expect(ChatPrompt.tools(shortcuts: []).count == ToolName.allCases.count - 1 - integrationTools)
    }

    @Test func everyToolHasAssistantStrings() {
        let strings = AssistantStrings(language: .pl)
        for tool in ToolName.allCases {
            let key = "tool.\(tool.rawValue).progress"
            #expect(strings.string(key) != key, "\(key)")
        }
    }
}

@MainActor
@Suite("Integrations")
struct IntegrationTests {
    @Test func catalogMatchesTheToolContract() {
        // Every integration tool belongs to a known integration…
        let contractIntegrations = Set(ToolContract.bundled.tools.compactMap(\.integration))
        #expect(contractIntegrations == Set(IntegrationID.allCases.map(\.rawValue)))
        // …and each integration's page lists exactly its tools, in contract order.
        for integration in Integration.all {
            let contractTools = ToolContract.bundled.tools(ofIntegration: integration.id.rawValue).map(\.name)
            #expect(integration.tools.map(\.name) == contractTools, "\(integration.id)")
            #expect(integration.tools.allSatisfy { !$0.title.isEmpty && !$0.summary.isEmpty })
        }
    }

    @Test func integrationsAreOffByDefaultAndPersist() {
        let defaults = UserDefaults(suiteName: "oko.tests.\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.enabledIntegrations.isEmpty)
        #expect(settings.defaultMusicProvider == .appleMusic)
        settings.enabledIntegrations = [.spotify]
        settings.defaultMusicProvider = .spotify
        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.enabledIntegrations == [.spotify])
        #expect(reloaded.defaultMusicProvider == .spotify)
        reloaded.wipe()
        #expect(SettingsStore(defaults: defaults).enabledIntegrations.isEmpty)
        #expect(SettingsStore(defaults: defaults).defaultMusicProvider == .appleMusic)
    }

    @Test func musicProviderFallsBackToAppleMusicWithoutItsIntegration() {
        let off = IntegrationSnapshot.resolve(enabled: [], preferred: .spotify)
        #expect(off.musicProvider == .appleMusic)
        #expect(off.contextMusicProvider == nil)
        #expect(off.integrationNames.isEmpty)
        let on = IntegrationSnapshot.resolve(enabled: [.spotify], preferred: .spotify)
        #expect(on.musicProvider == .spotify)
        #expect(on.contextMusicProvider == "spotify")
        #expect(on.integrationNames == ["spotify"])
        // Apple Music is the default, so the context doesn't name it (older proxies don't know the key).
        #expect(IntegrationSnapshot.resolve(enabled: [.spotify], preferred: .appleMusic).contextMusicProvider == nil)
    }

    @Test func spotifyIsUnavailableWithoutTheApp() {
        // The simulator has no Spotify app.
        let settings = SettingsStore(defaults: UserDefaults(suiteName: "oko.tests.\(UUID().uuidString)")!)
        settings.enabledIntegrations = [.spotify]
        settings.defaultMusicProvider = .spotify
        #expect(!Integration.spotify.unmetRequirements.isEmpty)
        #expect(IntegrationSnapshot.current(settings) == .none)
    }

    @Test func routerRefusesToolsOfInactiveIntegrations() async {
        let router = ToolRouter.standard(alarms: FakeAlarmScheduler())
        let block = ToolUseBlock(id: "toolu_test", name: "spotify_liked_songs", input: [:])
        let outcome = await router.execute(block, inputValid: true, context: makeContext())
        #expect(!outcome.ok)
        #expect(outcome.errorCode == .internal)
    }

    @Test func spotifySearchValidatesTheQuery() {
        let context = makeContext(integrations: IntegrationSnapshot.resolve(enabled: [.spotify], preferred: .appleMusic))
        let executor = SpotifySearchExecutor()
        #expect(executor.validate(call(.spotifySearch, ["query": "Kult"]), context: context) == nil)
        #expect(executor.validate(call(.spotifySearch, ["query": "   "]), context: context)?.code == .invalidArguments)
        #expect(executor.validate(call(.spotifySearch, ["query": .string(String(repeating: "a", count: 201))]), context: context)?.code == .invalidArguments)
        #expect(executor.validate(call(.spotifySearch, [:]), context: context)?.code == .invalidArguments)
    }

    @Test func sessionSendsIntegrationToolsAndProvider() {
        let snapshot = IntegrationSnapshot.resolve(enabled: [.spotify], preferred: .spotify)
        let runtime = SessionRuntime(toolContext: makeContext(integrations: snapshot), language: .en, voicePreset: "roger")
        let body = ChatPrompt.requestBody(
            language: "en", now: .now, voicePreset: "roger", shortcuts: runtime.shortcuts,
            integrations: runtime.integrations.integrationNames, musicProvider: runtime.integrations.contextMusicProvider, messages: []
        )
        #expect(body.tools.contains { $0["name"] == "spotify_search" })
        #expect(body.context.musicProvider == "spotify")
    }
}

@MainActor
@Suite("Executor input validation")
struct ExecutorInputTests {
    let context = makeContext()

    @Test func timerRange() {
        let executor = SetTimerExecutor()
        #expect(executor.validate(call(.setTimer, ["duration_seconds": 300]), context: context) == nil)
        #expect(executor.validate(call(.setTimer, ["duration_seconds": 0]), context: context)?.code == .invalidArguments)
        #expect(executor.validate(call(.setTimer, ["duration_seconds": 86_401]), context: context)?.code == .invalidArguments)
        #expect(executor.validate(call(.setTimer, ["label": "x"]), context: context)?.code == .invalidArguments)
    }

    @Test func alarmDateAndRepeatAreExclusive() {
        let executor = SetAlarmExecutor()
        #expect(executor.validate(call(.setAlarm, ["time": "07:30"]), context: context) == nil)
        #expect(executor.validate(call(.setAlarm, ["time": "07:30", "repeat": ["mon", "fri"]]), context: context) == nil)
        #expect(executor.validate(call(.setAlarm, ["time": "07:30", "date": "2099-01-01", "repeat": ["mon"]]), context: context)?.code == .invalidArguments)
        #expect(executor.validate(call(.setAlarm, ["time": "7:3"]), context: context)?.code == .invalidArguments)
        #expect(executor.validate(call(.setAlarm, ["time": "07:30", "repeat": ["mon", "mon"]]), context: context)?.code == .invalidArguments)
        #expect(executor.validate(call(.setAlarm, ["time": "07:30", "date": "2000-01-01"]), context: context)?.code == .invalidArguments)
    }

    @Test func callRecipientExclusivity() {
        let executor = StartCallExecutor()
        #expect(executor.validate(call(.startCall, ["contact": "Ania"]), context: context) == nil)
        #expect(executor.validate(call(.startCall, ["phone_number": "+48 600 100 200"]), context: context) == nil)
        #expect(executor.validate(call(.startCall, ["contact": "Ania", "phone_number": "600"]), context: context)?.code == .invalidArguments)
        #expect(executor.validate(call(.startCall, [:]), context: context)?.code == .invalidArguments)
    }

    @Test func eventRanges() {
        let executor = QueryEventsExecutor()
        #expect(executor.validate(call(.queryEvents, ["from": "2026-10-30", "to": "2026-10-31"]), context: context) == nil)
        #expect(executor.validate(call(.queryEvents, ["from": "2026-10-31", "to": "2026-10-30"]), context: context)?.code == .invalidArguments)
        #expect(executor.validate(call(.queryEvents, ["from": "2026-01-01", "to": "2026-06-01"]), context: context)?.code == .invalidArguments)
        let create = CreateEventExecutor()
        #expect(create.validate(call(.createEvent, ["title": "Dentysta", "start": "2026-10-30T10:00"]), context: context) == nil)
        #expect(create.validate(call(.createEvent, ["title": "", "start": "2026-10-30T10:00"]), context: context)?.code == .invalidArguments)
        #expect(create.validate(call(.createEvent, ["title": "X", "start": "2026-10-30T10:00", "end": "2026-10-30T09:00"]), context: context)?.code == .invalidArguments)
    }

    @Test func phoneDigits() {
        #expect(ContactSupport.phoneDigits("+48 (600) 100-200") == "+48600100200")
        #expect(ContactSupport.phoneDigits("600 100 200") == "600100200")
    }

    @Test func shortcutHandles() {
        let mappings = [ShortcutMapping(shortcutName: "Lights", instruction: "Lights on"), ShortcutMapping(shortcutName: "Groceries", instruction: "Add item")]
        #expect(RunShortcutExecutor.mapping(for: "s2", in: mappings)?.shortcutName == "Groceries")
        #expect(RunShortcutExecutor.mapping(for: "s3", in: mappings) == nil)
        #expect(RunShortcutExecutor.mapping(for: "x1", in: mappings) == nil)
    }
}

@MainActor
@Suite("Confirmation formatting")
struct ConfirmationFormattingTests {
    @Test func polishPluralDurations() {
        let strings = AssistantStrings(language: .pl)
        #expect(strings.duration(seconds: 60) == "1 minuta")
        #expect(strings.duration(seconds: 120) == "2 minuty")
        #expect(strings.duration(seconds: 300) == "5 minut")
        #expect(strings.format("tool.set_timer.confirmation", strings.duration(seconds: 300)) == "Minutnik ustawiony: 5 minut")
    }

    @Test func englishConfirmations() {
        let strings = AssistantStrings(language: .en)
        #expect(strings.format("tool.set_timer.confirmation", strings.duration(seconds: 300)) == "Timer set: 5 minutes")
        #expect(strings.string("tool.cancel_alarm.timer") == "Timer cancelled")
        #expect(strings.repeatDescription(["mon", "tue", "wed", "thu", "fri"]) == "weekdays")
    }

    @Test func assistantLanguageIsIndependentOfUILanguage() {
        #expect(AssistantStrings(language: .pl).string("hint.didnt_catch") == "Nic nie usłyszano.")
        #expect(AssistantStrings(language: .en).string("hint.didnt_catch") == "Didn't catch that.")
    }

    @Test func toolResultShape() throws {
        let outcome = ToolOutcome.success(call(.setTimer, [:]), fields: ["id": "a1", "label": .null], confirmation: "Timer set: 5 minutes")
        let json = try? JSONValue.parse(outcome.resultJSON)
        #expect(json?["ok"] == true)
        #expect(json?["confirmation"] == "Timer set: 5 minutes")
        #expect(json?["label"] == nil)
        let failure = ToolOutcome.failure(call(.queryEvents, [:]), ToolFailure(.permissionDenied, "Calendar access is off."))
        #expect(!failure.ok)
        #expect(failure.resultBlock.isError)
        #expect(try JSONValue.parse(failure.resultJSON)["error"]?["code"] == "permission_denied")
    }
}

@MainActor
@Suite("Alarm list")
struct AlarmBoardTests {
    private func makeBoard() async throws -> (AlarmBoard, FakeAlarmScheduler) {
        let scheduler = FakeAlarmScheduler(seeded: false)
        let soon = Date().addingTimeInterval(3_600)
        try await scheduler.scheduleAlarm(id: UUID(), schedule: .relative(hour: 7, minute: 0, weekdays: []), title: "A", metadata: OkoAlarmMetadata(kind: .alarm, label: nil))
        try await scheduler.scheduleAlarm(id: UUID(), schedule: .fixed(soon), title: "B", metadata: OkoAlarmMetadata(kind: .alarm, label: nil))
        let board = AlarmBoard(scheduler: scheduler)
        await board.refresh()
        return (board, scheduler)
    }

    @Test func listsAlarmsSoonestFirst() async throws {
        let (board, _) = try await makeBoard()
        #expect(board.items.count == 2)
        let fires = board.items.compactMap(\.nextFire)
        #expect(fires == fires.sorted())
    }

    @Test func deleteHidesUntilCommittedAndUndoRestores() async throws {
        let (board, scheduler) = try await makeBoard()
        let first = try #require(board.items.first)
        board.delete(first)
        #expect(board.items.count == 1)
        #expect(scheduler.alarms().count == 2)
        // A refresh while the list is open keeps it hidden.
        await board.refresh()
        #expect(board.items.count == 1)
        board.undoLastDeletion()
        #expect(board.items.map(\.id).contains(first.id))
        #expect(board.pendingDeletions.isEmpty)
    }

    @Test func commitCancelsDeletedAlarms() async throws {
        let (board, scheduler) = try await makeBoard()
        let first = try #require(board.items.first)
        board.delete(first)
        board.commitDeletions()
        #expect(board.pendingDeletions.isEmpty)
        #expect(scheduler.alarms().map(\.id.uuidString) == board.items.map(\.id))
        #expect(!scheduler.alarms().contains { $0.id.uuidString == first.id })
    }
}

@Suite("Shortcut URLs")
struct ShortcutURLTests {
    @Test func buildsXCallbackURLWithEncodedNestedCallbacks() throws {
        let url = try #require(ShortcutURLBuilder.runURL(name: "Grocery & list", input: "mleko + chleb", runId: "R1", scheme: "oko"))
        let text = url.absoluteString
        #expect(text.hasPrefix("shortcuts://x-callback-url/run-shortcut?name=Grocery%20%26%20list"))
        #expect(text.contains("&input=text&text=mleko%20%2B%20chleb"))
        #expect(text.contains("&x-success=oko://shortcut-callback%3Frun%3DR1%26status%3Dsuccess"))
        // The nested callback must decode back intact.
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first { $0.name == "x-error" }?.value == "oko://shortcut-callback?run=R1&status=error")
        #expect(components.queryItems?.first { $0.name == "name" }?.value == "Grocery & list")
    }

    @Test func parsesCallbacks() throws {
        let url = try #require(URL(string: "oko://shortcut-callback?run=R1&status=success&result=Lights%20on"))
        let parsed = try #require(ShortcutURLBuilder.parseCallback(url))
        #expect(parsed.runId == "R1")
        #expect(parsed.status == "success")
        #expect(parsed.result == "Lights on")
    }

    @Test func classifiesNotFound() {
        #expect(ShortcutURLBuilder.isNotFound("Couldn't find shortcut “Lights”"))
        #expect(ShortcutURLBuilder.isNotFound("Nie znaleziono skrótu"))
        #expect(!ShortcutURLBuilder.isNotFound("The operation timed out"))
    }
}

@Suite("Localization completeness")
struct LocalizationCompletenessTests {
    static let catalogs = ["Oko/Resources/Localizable.xcstrings", "Oko/Resources/Assistant.xcstrings", "Oko/Resources/InfoPlist.xcstrings", "OkoWidgets/Localizable.xcstrings"]

    @Test(arguments: catalogs)
    func everyKeyHasATranslatedPolishValue(path: String) throws {
        let repo = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: repo.appending(path: path))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: Any])
        var missing: [String] = []
        for (key, value) in strings {
            guard let entry = value as? [String: Any],
                  let localizations = entry["localizations"] as? [String: Any],
                  let polish = localizations["pl"] as? [String: Any]
            else { missing.append(key); continue }
            if let unit = polish["stringUnit"] as? [String: Any] {
                if unit["state"] as? String != "translated" { missing.append(key) }
            } else if polish["variations"] == nil {
                missing.append(key)
            }
        }
        #expect(missing.isEmpty, "Missing Polish: \(missing)")
    }
}

@MainActor
@Suite("Foreground wait")
struct ForegroundWaiterTests {
    /// Runs `action` once the waiter is suspended.
    private func wait(_ waiter: ForegroundWaiter, timeout: Duration = .seconds(5), then action: @escaping () -> Void) async -> Bool {
        async let result = waiter.wait(timeout: timeout)
        try? await Task.sleep(for: .milliseconds(50))
        action()
        return await result
    }

    @Test func arrivingInTimeSucceeds() async {
        let waiter = ForegroundWaiter()
        #expect(await wait(waiter) { waiter.arrived() })
    }

    @Test func cancellingFails() async {
        let waiter = ForegroundWaiter()
        #expect(await !wait(waiter) { waiter.cancel() })
    }

    @Test func timingOutFails() async {
        #expect(await !ForegroundWaiter().wait(timeout: .milliseconds(20)))
    }

    @Test func arrivingWithNobodyWaitingIsIgnored() async {
        let waiter = ForegroundWaiter()
        waiter.arrived()
        #expect(await !waiter.wait(timeout: .milliseconds(20)))
    }
}

@MainActor
@Suite("Off-screen confirmation")
struct OffScreenConfirmationTests {
    @Test(arguments: [ToolName.updateEvent, .deleteEvent, .updateReminder, .deleteReminder])
    func confirmationToolsDoNotRequireTheForeground(tool: ToolName) throws {
        let metadata = try #require(ToolContract.bundled.metadata(for: tool))
        #expect(metadata.requiresConfirmation)
        #expect(!metadata.requiresForeground)
    }

    @Test func detailIsCapped() {
        let confirmation = OkoSessionAttributes.ContentState.Confirmation(
            id: "x", detail: String(repeating: "a", count: 200), confirmTitle: "Delete", destructive: true
        )
        #expect(confirmation.detail.count == 80)
    }
}

@MainActor
@Suite("Session helpers")
struct SessionHelperTests {
    @Test func firstSentence() {
        #expect(SessionController.firstSentence("Jutro masz dwa spotkania. Pierwsze o dziesiątej.") == "Jutro masz dwa spotkania.")
        #expect(SessionController.firstSentence("No terminator") == "No terminator")
    }

    @Test func handleTableReusesHandles() {
        let table = HandleTable()
        let id = UUID()
        let first = table.handle(for: .alarmKit(id))
        #expect(first == "a1")
        #expect(table.handle(for: .alarmKit(id)) == "a1")
        #expect(table.handle(for: .alarmKit(UUID())) == "a2")
        #expect(table.handle(forContact: "X") == "c1")
        #expect(table.alarm("a1") == .alarmKit(id))
        table.reset()
        #expect(table.alarm("a1") == nil)
    }

    @Test func effectiveVoicePreset() {
        let settings = SettingsStore(defaults: UserDefaults(suiteName: "oko.tests.\(UUID().uuidString)")!)
        let catalog = FakeChatClient.demoCatalog
        #expect(settings.effectiveVoicePreset(for: .pl, catalog: nil) == "kasia")
        #expect(settings.effectiveVoicePreset(for: .en, catalog: nil) == "roger")
        settings.voicePresetByLanguage = ["pl": "monika"]
        #expect(settings.effectiveVoicePreset(for: .pl, catalog: catalog) == "monika")
        #expect(settings.effectiveVoicePreset(for: .en, catalog: catalog) == "roger")  // chosen per language
        settings.voicePresetByLanguage = ["pl": "pl_9"]  // no longer in the catalog
        #expect(settings.effectiveVoicePreset(for: .pl, catalog: catalog) == "kasia")
        settings.voicePresetByLanguage = ["pl": "roger"]  // English only
        #expect(settings.effectiveVoicePreset(for: .pl, catalog: catalog) == "kasia")
        settings.voicePresetByLanguage = ["pl": "norwid", "en": "norwid"]  // shared
        #expect(settings.effectiveVoicePreset(for: .pl, catalog: catalog) == "norwid")
        #expect(settings.effectiveVoicePreset(for: .en, catalog: catalog) == "norwid")
    }

    @Test func timerThenUndoCancelsTheAlarm() async {
        let context = makeContext()
        let outcome = await SetTimerExecutor().run(call(.setTimer, ["duration_seconds": 300]), context: context)
        #expect(outcome.ok)
        #expect(outcome.confirmation == "Timer set: 5 minutes")
        guard case .alarm(let id)? = outcome.undo else {
            Issue.record("Expected an AlarmKit undo")
            return
        }
        #expect(context.alarms.alarms().contains { $0.id == id })
        #expect(await UndoPerformer.perform(.alarm(id), context: context))
        #expect(!context.alarms.alarms().contains { $0.id == id })
    }

    @Test func requestBodyUsesHandlesNotNames() {
        let mappings = [ShortcutMapping(shortcutName: "Secret Name", instruction: "Turn on the lights")]
        let runtime = SessionRuntime(toolContext: makeContext(mappings: mappings), language: .pl, voicePreset: "kasia")
        #expect(runtime.shortcuts == [ChatShortcut(handle: "s1", instruction: "Turn on the lights", inputDescription: nil)])
    }

    @Test func writingStyleReachesOnlyMarkedShortcutsWithSamples() {
        let mappings = [
            ShortcutMapping(shortcutName: "Slack", instruction: "Posts to Slack", input: .init(description: "the post", useWritingStyle: true)),
            ShortcutMapping(shortcutName: "Groceries", instruction: "Adds groceries", input: .init(description: "the items")),
            ShortcutMapping(shortcutName: "Lights", instruction: "Lights on"),
        ]
        let styled = SessionRuntime(
            toolContext: makeContext(mappings: mappings), language: .en, voicePreset: "roger", writingSamples: [" hey!! ", "", "ok cool"]
        )
        #expect(styled.writingSamples == ["hey!!", "ok cool"])
        #expect(styled.shortcuts.map(\.useWritingStyle) == [true, false, false])
        let body = ChatPrompt.requestBody(
            language: "en", now: .now, voicePreset: "roger", shortcuts: styled.shortcuts, writingSamples: styled.writingSamples, messages: []
        )
        #expect(body.context.writingSamples == ["hey!!", "ok cool"])

        // Without samples nothing is marked: there is no style to imitate.
        let plain = SessionRuntime(toolContext: makeContext(mappings: mappings), language: .en, voicePreset: "roger", writingSamples: ["  "])
        #expect(plain.writingSamples.isEmpty)
        #expect(plain.shortcuts.allSatisfy { !$0.useWritingStyle })
    }

    @Test func mappingsSavedBeforeTheStyleOptionStillDecode() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","shortcutName":"Slack","instruction":"Posts","askBeforeRunning":true,"input":{"description":"the post"}}"#
        let mapping = try JSONDecoder().decode(ShortcutMapping.self, from: Data(old.utf8))
        #expect(mapping.input == .init(description: "the post", useWritingStyle: false))
        let roundTrip = try JSONDecoder().decode(ShortcutMapping.self, from: JSONEncoder().encode(
            ShortcutMapping(shortcutName: "Slack", instruction: "Posts", input: .init(description: "the post", useWritingStyle: true))
        ))
        #expect(roundTrip.input?.useWritingStyle == true)
    }

    @Test func writingSamplesPersistAndWipe() {
        let defaults = UserDefaults(suiteName: "oko.tests.\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults, uiTestMode: true)
        settings.writingSamples = ["hey!!", "", "", ""]
        #expect(SettingsStore(defaults: defaults, uiTestMode: true).effectiveWritingSamples == ["hey!!"])
        settings.wipe()
        #expect(SettingsStore(defaults: defaults, uiTestMode: true).writingSamples.isEmpty)
    }

    @Test func autoFinishIsOnAfterTwoSecondsByDefaultAndPersists() {
        let defaults = UserDefaults(suiteName: "oko.tests.\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.autoFinishListening)
        #expect(settings.autoFinishDelay == 2)
        settings.autoFinishListening = false
        settings.autoFinishDelay = 5
        let reloaded = SettingsStore(defaults: defaults)
        #expect(!reloaded.autoFinishListening)
        #expect(reloaded.autoFinishDelay == 5)
        settings.wipe()
        let wiped = SettingsStore(defaults: defaults)
        #expect(wiped.autoFinishListening)
        #expect(wiped.autoFinishDelay == 2)
    }

    @Test func autoFinishDelayOutOfRangeIsClamped() {
        let defaults = UserDefaults(suiteName: "oko.tests.\(UUID().uuidString)")!
        defaults.set(30, forKey: "settings.autoFinishDelay")
        #expect(SettingsStore(defaults: defaults).autoFinishDelay == 6)
        #expect(SettingsStore.clampedAutoFinishDelay(0) == 2)
    }
}

@MainActor
@Suite("Speech capture")
struct SpeechCaptureTests {
    /// Audio captured while the recognizer is still being set up is queued, then converted in full
    /// once the converter starts (here only after capture has already stopped).
    @Test func audioCapturedBeforeTheRecognizerIsReadyIsKept() async throws {
        let micFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let analyzerFormat = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false))
        let (captured, capture) = AsyncStream<CapturedAudio>.makeStream(bufferingPolicy: .bufferingNewest(SpeechInput.maxBacklog))
        // One second of a 440 Hz tone in ten buffers.
        for chunk in 0..<10 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: 4800))
            buffer.frameLength = 4800
            let samples = try #require(buffer.floatChannelData?[0])
            for index in 0..<4800 {
                samples[index] = Float(sin(2 * .pi * 440 * Double(chunk * 4800 + index) / 48_000)) * 0.5
            }
            capture.yield(CapturedAudio(buffer))
        }
        capture.finish()

        let (inputs, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream()
        await SpeechInput.convert(captured, to: analyzerFormat, into: inputContinuation)

        var frames = 0
        for await input in inputs {
            #expect(input.buffer.format == analyzerFormat)
            frames += Int(input.buffer.frameLength)
        }
        // One second at 16 kHz, including the ~60 ms the resampler only releases when flushed.
        #expect(abs(frames - 16_000) < 50)
    }
}

@MainActor
@Suite("What's New")
struct WhatsNewCenterTests {
    private let defaults = UserDefaults(suiteName: "oko.tests.\(UUID().uuidString)")!
    private let config = AppConfig(bundle: .main, arguments: [])

    private func center(_ settings: SettingsStore) -> WhatsNewCenter {
        WhatsNewCenter(settings: settings, config: config, currentVersion: "1.1")
    }

    @Test func firstInstallRecordsTheVersionAndShowsNothing() {
        let settings = SettingsStore(defaults: defaults)
        #expect(center(settings).pending == nil)
        #expect(settings.lastLaunchedVersion == "1.1")
        // Finishing onboarding in this run doesn't show the notes on the next launch.
        settings.onboardingCompleted = true
        #expect(center(SettingsStore(defaults: defaults)).pending == nil)
    }

    @Test func updateFromOnePointZeroShowsTheNotesUntilSeen() {
        SettingsStore(defaults: defaults).onboardingCompleted = true
        let settings = SettingsStore(defaults: defaults)
        let first = center(settings)
        #expect(first.pending?.version == "1.1")
        #expect(settings.lastLaunchedVersion == nil)
        // Quitting before Continue shows them again.
        #expect(center(SettingsStore(defaults: defaults)).pending?.version == "1.1")
        first.markSeen()
        #expect(first.pending == nil)
        #expect(center(SettingsStore(defaults: defaults)).pending == nil)
    }

    @Test func accountWipeKeepsTheNotesHidden() {
        let settings = SettingsStore(defaults: defaults)
        settings.onboardingCompleted = true
        settings.wipe()
        #expect(settings.lastLaunchedVersion == AppVersion.current)
    }

    @Test func everyReleaseNotesVersionIsUnique() {
        #expect(Set(ReleaseNotes.all.map(\.version)).count == ReleaseNotes.all.count)
    }
}
