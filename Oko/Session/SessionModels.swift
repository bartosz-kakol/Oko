import Foundation
import OkoKit

nonisolated enum ListeningMode: Sendable, Equatable {
    case initial
    case followUp
}

/// The session state machine states.
nonisolated enum SessionState: Sendable, Equatable {
    case idle
    /// Speech model for the assistant language is being installed.
    case preparing(progress: Double)
    /// Activated; the audio session and engine are coming up. No runtime exists yet.
    case starting
    case listening(ListeningMode)
    /// The user is typing a prompt; the microphone is off.
    case typing
    case finalizing
    case thinking
    case responding
    case runningTool(label: String)
    case awaitingConfirmation
    case awaitingSheet
    case ended

    var isListening: Bool {
        if case .listening = self { return true }
        return false
    }

    /// States in which an activation interrupts the turn.
    var isInTurn: Bool {
        switch self {
        case .thinking, .responding, .runningTool: true
        default: false
        }
    }
}

/// Screens that block the app.
nonisolated enum BlockingReason: Sendable, Equatable {
    case banned
    case unsupported
}

/// A local confirmation card.
struct ActionCard: Equatable {
    enum State: Equatable {
        case normal
        case undone
        case cancelled
    }

    let toolUseId: String
    let icon: CardIcon
    var text: String
    var undo: UndoAction?
    var undoDeadline: Date?
    var state: State = .normal
    /// True once the result was sent to the model (Undo then adds a note instead).
    var sentToModel = false
}

/// A failure card. The message is in the assistant language.
struct ErrorCard: Equatable {
    enum Action: Equatable {
        case openSettings
    }

    let message: String
    var action: Action?
}

/// One entry of the on-screen transcript. Lives in memory only.
struct TranscriptItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case user(String)
        case assistant(String, streaming: Bool)
        case thinking(String, streaming: Bool)
        case action(ActionCard)
        case confirmation(ConfirmationRequest, resolved: Bool?)
        case error(ErrorCard)
        case shared([Disclosure])
    }

    let id = UUID()
    var kind: Kind
}
