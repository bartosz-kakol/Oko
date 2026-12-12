import Foundation
import OkoKit

/// `error.code` values in failed tool results.
nonisolated enum ToolErrorCode: String, Sendable {
    case invalidArguments = "invalid_arguments"
    case permissionDenied = "permission_denied"
    case deviceLocked = "device_locked"
    case requiresForeground = "requires_foreground"
    case notFound = "not_found"
    case notWritable = "not_writable"
    case ambiguousContact = "ambiguous_contact"
    case ambiguousNumber = "ambiguous_number"
    case unavailable
    case timeout
    case shortcutFailed = "shortcut_failed"
    case aborted
    case `internal`
    case userDeclined = "user_declined"
}

/// A failed tool execution. `message` is a short English diagnostic for the model (never shown).
nonisolated struct ToolFailure: Error, Sendable {
    var code: ToolErrorCode
    var message: String
    var extra: [String: JSONValue] = [:]

    init(_ code: ToolErrorCode, _ message: String = "", extra: [String: JSONValue] = [:]) {
        self.code = code
        self.message = message
        self.extra = extra
    }
}

/// Local Undo for a successful action.
nonisolated enum UndoAction: Sendable, Equatable {
    case alarm(UUID)
    case notification(String)
    case event(String)
    case reminder(String)
}

/// A "Shared with Oko's AI" disclosure. `summary` is in the UI language.
nonisolated struct Disclosure: Sendable, Equatable, Identifiable {
    let id = UUID()
    let summary: String
    var payloadJSON: String
}

/// The outcome of one executed tool call.
struct ToolOutcome {
    let toolUseId: String
    let toolName: ToolName?
    var ok: Bool
    var resultJSON: String
    var needsModel: Bool = false
    /// Localized in the assistant language; shown on the card.
    var confirmation: String?
    var undo: UndoAction?
    var disclosure: Disclosure?
    var userDeclined: Bool = false
    /// `play_music` / `start_call` success ends the session instead of follow-up listening.
    var endsSession: Bool = false
    var errorCode: ToolErrorCode?
    /// `compose_message`: the sheet is up; delivery status arrives later.
    var awaitsDelivery: Bool = false

    var isError: Bool { !ok && !userDeclined }

    var resultBlock: ToolResultBlock {
        ToolResultBlock(toolUseId: toolUseId, contentJSON: resultJSON, isError: !ok)
    }

    // MARK: Builders

    /// Max length of a result string.
    static let maxResultLength = 8_000

    static func success(_ call: ToolCall, fields: [String: JSONValue] = [:], confirmation: String? = nil, undo: UndoAction? = nil, disclosure: Disclosure? = nil) -> ToolOutcome {
        var object = fields.compactingNulls()
        object["ok"] = true
        if let confirmation { object["confirmation"] = .string(confirmation) }
        let json = JSONValue.object(object).jsonString()
        var outcome = ToolOutcome(toolUseId: call.id, toolName: call.tool, ok: true, resultJSON: json, confirmation: confirmation, undo: undo)
        if var disclosure {
            disclosure.payloadJSON = json
            outcome.disclosure = disclosure
        }
        return outcome
    }

    static func failure(_ call: ToolCall, _ failure: ToolFailure) -> ToolOutcome {
        ToolOutcome.failure(toolUseId: call.id, tool: call.tool, failure)
    }

    static func failure(toolUseId: String, tool: ToolName?, _ failure: ToolFailure) -> ToolOutcome {
        var error: [String: JSONValue] = ["code": .string(failure.code.rawValue)]
        if !failure.message.isEmpty { error["message"] = .string(failure.message) }
        var object = failure.extra
        object["ok"] = false
        object["error"] = .object(error)
        return ToolOutcome(toolUseId: toolUseId, toolName: tool, ok: false, resultJSON: JSONValue.object(object).jsonString(), errorCode: failure.code)
    }

    static func declined(_ call: ToolCall) -> ToolOutcome {
        var outcome = failure(call, ToolFailure(.userDeclined))
        outcome.userDeclined = true
        return outcome
    }

    static func aborted(toolUseId: String, tool: ToolName?) -> ToolOutcome {
        failure(toolUseId: toolUseId, tool: tool, ToolFailure(.aborted))
    }
}

/// A tool call ready for execution.
struct ToolCall {
    let id: String
    let name: String
    let input: JSONValue

    var tool: ToolName? { ToolName(rawValue: name) }

    func decode<T: Decodable>(_ type: T.Type) throws(ToolFailure) -> T {
        do {
            return try input.decode(T.self)
        } catch {
            throw ToolFailure(.invalidArguments, "Input does not match the schema.")
        }
    }
}

/// Trims a list so the encoded result stays below 8,000 characters, setting `truncated`.
func fitList(_ items: [JSONValue], key: String, extra: [String: JSONValue] = [:], call: ToolCall, confirmation: String? = nil, disclosure: (Int) -> Disclosure?) -> ToolOutcome {
    var count = items.count
    while true {
        var fields = extra
        fields[key] = .array(Array(items.prefix(count)))
        fields["truncated"] = .bool(count < items.count || (extra["truncated"]?.boolValue ?? false))
        let outcome = ToolOutcome.success(call, fields: fields, confirmation: confirmation, disclosure: disclosure(count))
        if outcome.resultJSON.count <= ToolOutcome.maxResultLength || count == 0 { return outcome }
        count -= 1
    }
}

// MARK: Cards

/// The kind of action, for card icons.
nonisolated enum CardIcon: String, Sendable {
    case timer = "timer"
    case alarm = "alarm"
    case calendar = "calendar"
    case checklist = "checklist"
    case phone = "phone.fill"
    case message = "message.fill"
    case music = "music.note"
    case shortcut = "square.stack.3d.up.fill"
    case location = "location.fill"
    case contact = "person.crop.circle"
    case cancelled = "xmark.circle"
    case generic = "checkmark.circle"

    static func forTool(_ tool: ToolName?) -> CardIcon {
        switch tool {
        case .setTimer: .timer
        case .setAlarm, .listAlarms, .cancelAlarm: .alarm
        case .listCalendars, .queryEvents, .createEvent, .updateEvent, .deleteEvent: .calendar
        case .queryReminders, .createReminder, .updateReminder, .deleteReminder: .checklist
        case .findContact: .contact
        case .startCall: .phone
        case .composeMessage: .message
        case .playMusic, .musicControl, .spotifySearch, .spotifyLikedSongs: .music
        case .currentLocation: .location
        case .runShortcut: .shortcut
        case nil: .generic
        }
    }
}

/// A confirm-before-acting card. Title and buttons use the UI language.
struct ConfirmationRequest: Identifiable, Equatable {
    let id = UUID()
    let icon: CardIcon
    let title: String
    let lines: [String]
    let confirmTitle: String
    let destructive: Bool
}
