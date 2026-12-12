import Foundation

/// Maps short per-session handles to native identifiers so native IDs never reach the model.
/// In memory only; cleared at session end.
final class HandleTable {
    enum AlarmRef: Equatable {
        case alarmKit(UUID)
        case notification(String)
    }

    struct EventRef: Equatable {
        let eventIdentifier: String
        let occurrenceStart: Date
    }

    private var alarms: [String: AlarmRef] = [:]
    private var events: [String: EventRef] = [:]
    private var reminders: [String: String] = [:]
    private var contacts: [String: String] = [:]
    private var counters: [Character: Int] = [:]

    private func next(_ prefix: Character) -> String {
        let value = (counters[prefix] ?? 0) + 1
        counters[prefix] = value
        return "\(prefix)\(value)"
    }

    private func handle<Ref: Equatable>(for ref: Ref, in table: inout [String: Ref], prefix: Character) -> String {
        if let existing = table.first(where: { $0.value == ref })?.key { return existing }
        let handle = next(prefix)
        table[handle] = ref
        return handle
    }

    func handle(for alarm: AlarmRef) -> String { handle(for: alarm, in: &alarms, prefix: "a") }
    func handle(for event: EventRef) -> String { handle(for: event, in: &events, prefix: "e") }
    func handle(forReminder identifier: String) -> String { handle(for: identifier, in: &reminders, prefix: "r") }
    func handle(forContact identifier: String) -> String { handle(for: identifier, in: &contacts, prefix: "c") }

    func alarm(_ handle: String) -> AlarmRef? { alarms[handle] }
    func event(_ handle: String) -> EventRef? { events[handle] }
    func reminder(_ handle: String) -> String? { reminders[handle] }
    func contact(_ handle: String) -> String? { contacts[handle] }

    func removeAlarm(_ handle: String) { alarms[handle] = nil }

    func reset() {
        alarms = [:]
        events = [:]
        reminders = [:]
        contacts = [:]
        counters = [:]
    }
}
