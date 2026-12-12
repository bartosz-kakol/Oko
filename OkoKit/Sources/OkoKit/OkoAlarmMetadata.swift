#if os(iOS)
import AlarmKit
import Foundation

/// Metadata attached to every AlarmKit alarm Oko schedules.
public struct OkoAlarmMetadata: AlarmMetadata {
    public enum Kind: String, Codable, Sendable, Hashable {
        case timer, alarm
    }

    public var kind: Kind
    public var label: String?

    public init(kind: Kind, label: String?) {
        self.kind = kind
        self.label = label
    }
}
#endif
