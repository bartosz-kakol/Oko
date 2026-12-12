import CoreLocation
import EventKit
import Foundation
import os
import OkoKit
import OkoNameMatch
import UIKit

/// UI hooks the executors need. Implemented by `SessionController`.
protocol ToolPresenting: AnyObject {
    func showProgress(_ label: String)
    /// Shows a confirmation card and waits (≤ 60 s) for Confirm (true) or Cancel (false).
    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool
    /// True if a confirmation can be answered without opening Oko (from the Live Activity).
    var canConfirmOffScreen: Bool { get }
    /// Asks the user to tap the Live Activity and waits for Oko to come to the foreground.
    func waitForForeground() async -> Bool
    /// Presents the message compose sheet. Returns true once presented.
    func presentMessageCompose(_ request: MessageComposeRequest) -> Bool
    func playEarcon(_ earcon: Earcon)
    /// Called by a music tool before it changes playback. The music Oko paused at session start is
    /// then not resumed at the end. `startsPlayback`: the tool is about to start playing, so a
    /// session that pauses other audio lets it play instead of being interrupted by it.
    func musicWillChange(startsPlayback: Bool) async
}

/// A pre-filled message sheet request.
struct MessageComposeRequest: Identifiable {
    enum Delivery: String { case sent, cancelled, failed }

    let id = UUID()
    let toolUseId: String
    let recipients: [String]
    let body: String
}

/// Per-session execution environment for tools.
final class ToolContext {
    let settings: SettingsStore
    /// Frozen at session start (handles `s1…sN` follow this order).
    let mappings: [ShortcutMapping]
    /// Frozen at session start, like the mappings: they decide which tools the model gets.
    let integrations: IntegrationSnapshot
    let handles = HandleTable()
    let eventStore: EKEventStore
    let lockMonitor: LockStateMonitor
    let alarms: any AlarmScheduling
    let shortcutRunner: ShortcutRunner
    weak var presenter: ToolPresenting?
    var strings: AssistantStrings
    /// Contacts snapshot + name index, built lazily on the first contact tool call.
    var contacts: ContactDirectory?
    /// Held for the whole session once location is used.
    var locationSession: CLServiceSession?

    init(
        settings: SettingsStore, mappings: [ShortcutMapping], integrations: IntegrationSnapshot = .none, eventStore: EKEventStore,
        lockMonitor: LockStateMonitor, alarms: any AlarmScheduling, shortcutRunner: ShortcutRunner
    ) {
        self.settings = settings
        self.mappings = mappings
        self.integrations = integrations
        self.eventStore = eventStore
        self.lockMonitor = lockMonitor
        self.alarms = alarms
        self.shortcutRunner = shortcutRunner
        strings = AssistantStrings(language: settings.assistantLanguage)
    }

    var isForeground: Bool { UIApplication.shared.applicationState == .active }

    /// Returns true once Oko is on screen, after asking the user to bring it there if needed.
    func ensureForeground() async -> Bool {
        if isForeground { return true }
        return await presenter?.waitForForeground() ?? false
    }

    /// Session end: release everything.
    func invalidate() {
        handles.reset()
        contacts = nil
        locationSession?.invalidate()
        locationSession = nil
    }

    func progressLabel(for tool: ToolName) -> String {
        strings.string("tool.\(tool.rawValue).progress")
    }
}

/// Executes one tool. Implementations decode their own input type.
protocol ToolExecutor {
    var name: ToolName { get }
    /// Decodes and validates the input (step 1 of the pipeline).
    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure?
    /// Permission check, confirmation, and the action itself.
    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome
}

/// The execution pipeline: decode → lock → foreground → (executor: permission,
/// confirmation, action).
final class ToolRouter {
    let contract: ToolContract
    private var executors: [ToolName: any ToolExecutor] = [:]

    init(contract: ToolContract = .bundled, executors: [any ToolExecutor]) {
        self.contract = contract
        for executor in executors { self.executors[executor.name] = executor }
    }

    static func standard(alarms: any AlarmScheduling) -> ToolRouter {
        ToolRouter(executors: [
            SetTimerExecutor(), SetAlarmExecutor(), ListAlarmsExecutor(), CancelAlarmExecutor(),
            ListCalendarsExecutor(), QueryEventsExecutor(), CreateEventExecutor(), UpdateEventExecutor(), DeleteEventExecutor(),
            QueryRemindersExecutor(), CreateReminderExecutor(), UpdateReminderExecutor(), DeleteReminderExecutor(),
            FindContactExecutor(), StartCallExecutor(), ComposeMessageExecutor(),
            PlayMusicExecutor(), MusicControlExecutor(),
            CurrentLocationExecutor(),
            RunShortcutExecutor(),
            SpotifySearchExecutor(), SpotifyLikedSongsExecutor(),
        ])
    }

    var registeredNames: Set<ToolName> { Set(executors.keys) }

    func behavior(of name: String) -> ToolBehavior {
        ToolName(rawValue: name).flatMap { contract.metadata(for: $0)?.behavior } ?? .returnToModel
    }

    func execute(_ block: ToolUseBlock, inputValid: Bool, context: ToolContext) async -> ToolOutcome {
        let call = ToolCall(id: block.id, name: block.name, input: block.input)
        guard let tool = call.tool, let executor = executors[tool], let metadata = contract.metadata(for: tool) else {
            return .failure(call, ToolFailure(.internal, "Unknown tool."))
        }
        // Integration tools are sent only while their integration is active; refuse any others.
        if let integration = metadata.integration, !context.integrations.integrationNames.contains(integration) {
            return .failure(call, ToolFailure(.internal, "Unknown tool."))
        }
        Log.tools.info("Executing \(tool.rawValue, privacy: .public)")

        // 1. Decode / validate.
        guard inputValid else { return .failure(call, ToolFailure(.invalidArguments, "Input is not valid JSON.")) }
        if let failure = executor.validate(call, context: context) {
            return .failure(call, failure)
        }

        // 2. Lock check for personal-data tools.
        if metadata.personal, !context.lockMonitor.isProtectedDataAvailable {
            context.presenter?.showProgress(context.strings.string("lock.unlock_to_continue"))
            context.presenter?.playEarcon(.attention)
            guard await context.lockMonitor.waitForUnlock(timeout: .seconds(30)) else {
                return .failure(call, ToolFailure(.deviceLocked, "The device stayed locked."))
            }
        }

        // 3. Foreground check.
        let needsScreen = metadata.requiresForeground || (metadata.requiresConfirmation && context.presenter?.canConfirmOffScreen != true)
        if needsScreen, await !context.ensureForeground() {
            return .failure(call, ToolFailure(.requiresForeground, "Oko must be open on screen."))
        }

        context.presenter?.showProgress(context.progressLabel(for: tool))
        return await executor.run(call, context: context)
    }
}
