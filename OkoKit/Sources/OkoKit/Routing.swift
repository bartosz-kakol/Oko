import Foundation

/// Where one tool outcome goes.
public enum ToolRoute: Sendable, Equatable {
    /// Shown as a local confirmation; no model call.
    case local
    /// Sent back to Claude in a follow-up `/chat` call.
    case model
}

/// The routing rule that skips the second model call for simple actions.
public enum Routing {
    /// At most this many `/chat` calls per turn.
    public static let maxModelCallsPerTurn = 4

    public static func route(behavior: ToolBehavior, ok: Bool, needsModel: Bool, userDeclined: Bool) -> ToolRoute {
        if userDeclined { return .local }
        if !ok { return .model }
        switch behavior {
        case .returnToModel: return .model
        case .conditional: return needsModel ? .model : .local
        case .localConfirm: return .local
        }
    }

    /// True if any outcome of the assistant message needs another model call.
    public static func needsModelCall(_ routes: [ToolRoute]) -> Bool {
        routes.contains(.model)
    }

    /// The synthetic result used for calls that never executed.
    public static let abortedResultJSON = #"{"error":{"code":"aborted"},"ok":false}"#
}
