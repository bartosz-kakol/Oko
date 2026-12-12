import Foundation

/// Every tool name the model may call.
public enum ToolName: String, CaseIterable, Sendable, Codable, Hashable {
    case setTimer = "set_timer"
    case setAlarm = "set_alarm"
    case listAlarms = "list_alarms"
    case cancelAlarm = "cancel_alarm"
    case listCalendars = "list_calendars"
    case queryEvents = "query_events"
    case createEvent = "create_event"
    case updateEvent = "update_event"
    case deleteEvent = "delete_event"
    case queryReminders = "query_reminders"
    case createReminder = "create_reminder"
    case updateReminder = "update_reminder"
    case deleteReminder = "delete_reminder"
    case findContact = "find_contact"
    case startCall = "start_call"
    case composeMessage = "compose_message"
    case playMusic = "play_music"
    case musicControl = "music_control"
    case currentLocation = "current_location"
    case runShortcut = "run_shortcut"
    // Integrations (sent only while the integration is on and its requirements are met).
    case spotifySearch = "spotify_search"
    case spotifyLikedSongs = "spotify_liked_songs"
}

/// The routing behavior a tool declares.
public enum ToolBehavior: String, Sendable, Codable, Hashable {
    case localConfirm = "local_confirm"
    case returnToModel = "return_to_model"
    case conditional
}

/// One tool as listed in `Resources/tools.json`: Oko's routing metadata plus the
/// description and JSON Schema sent to the model.
public struct ToolMetadata: Sendable, Codable, Hashable {
    public var name: ToolName
    public var behavior: ToolBehavior
    public var personal: Bool
    public var requiresForeground: Bool
    public var requiresConfirmation: Bool
    public var undo: Bool
    /// The integration the tool belongs to (`IntegrationID` raw value), or nil for a core tool.
    public var integration: String?
    public var description: String
    public var inputSchema: JSONValue

    public init(
        name: ToolName, behavior: ToolBehavior, personal: Bool, requiresForeground: Bool, requiresConfirmation: Bool, undo: Bool,
        integration: String? = nil, description: String = "", inputSchema: JSONValue = ["type": "object", "properties": [:]]
    ) {
        self.name = name
        self.behavior = behavior
        self.personal = personal
        self.requiresForeground = requiresForeground
        self.requiresConfirmation = requiresConfirmation
        self.undo = undo
        self.integration = integration
        self.description = description
        self.inputSchema = inputSchema
    }

    private enum CodingKeys: String, CodingKey {
        case name, behavior, personal, undo, integration, description
        case requiresForeground = "requires_foreground"
        case requiresConfirmation = "requires_confirmation"
        case inputSchema = "input_schema"
    }
}

/// The app's tool catalog. The app sends the definitions with every `/chat` request (see
/// `ChatPrompt`). The proxy accepts only definitions whose hashes it knows: after changing one,
/// update `Fixtures/chat_tools.json` and add it to the proxy's `known_tools.json`.
public struct ToolContract: Sendable, Codable, Hashable {
    public var version: Int
    public var tools: [ToolMetadata]

    /// `Resources/tools.json`, bundled with OkoKit.
    public static let bundled: ToolContract = {
        guard let url = Bundle.module.url(forResource: "tools", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let contract = try? JSONDecoder().decode(ToolContract.self, from: data)
        else {
            preconditionFailure("OkoKit: bundled tools.json is missing or invalid")
        }
        return contract
    }()

    public func metadata(for name: ToolName) -> ToolMetadata? {
        tools.first { $0.name == name }
    }

    /// The tools of one integration, in contract order.
    public func tools(ofIntegration integration: String) -> [ToolMetadata] {
        tools.filter { $0.integration == integration }
    }
}
