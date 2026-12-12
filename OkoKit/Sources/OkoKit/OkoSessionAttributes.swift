#if os(iOS)
import ActivityKit
import Foundation

/// Live Activity attributes for an Oko session. Coarse states only.
public struct OkoSessionAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public enum Phase: String, Codable, Sendable {
            case listening, thinking, action, result
        }

        public enum ResultKind: String, Codable, Sendable {
            case success, failure, info
        }

        /// A pending action the user can approve or cancel from the Live Activity.
        public struct Confirmation: Codable, Hashable, Sendable {
            public var id: String
            /// What is being approved, at most 80 characters.
            public var detail: String
            public var confirmTitle: String
            public var destructive: Bool

            public init(id: String, detail: String, confirmTitle: String, destructive: Bool) {
                self.id = id
                self.detail = ContentState.truncate(detail, to: 80)
                self.confirmTitle = confirmTitle
                self.destructive = destructive
            }
        }

        public var phase: Phase
        /// Action progress label, at most 40 characters.
        public var label: String?
        /// One line, at most 80 characters, already localized.
        public var result: String?
        public var resultKind: ResultKind?
        public var confirmation: Confirmation?

        public init(phase: Phase, label: String? = nil, result: String? = nil, resultKind: ResultKind? = nil, confirmation: Confirmation? = nil) {
            self.phase = phase
            self.label = label.map { String($0.prefix(40)) }
            self.result = result.map { Self.truncate($0, to: 80) }
            self.resultKind = resultKind
            self.confirmation = confirmation
        }

        fileprivate static func truncate(_ text: String, to limit: Int) -> String {
            text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
        }
    }

    /// Fixed for the activity's life; the widget can't read the app's environment.
    public var accentTheme: AccentTheme

    public init(accentTheme: AccentTheme = .default) {
        self.accentTheme = accentTheme
    }
}
#endif
