import EventKit
import Foundation
import OkoKit

/// Shared EventKit helpers: permissions, allowed calendars, defaults, and date conversion.
enum EventKitSupport {
    /// Permission check of the pipeline.
    static func ensureAccess(_ type: EKEntityType, context: ToolContext) async -> ToolFailure? {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess:
            return nil
        case .notDetermined:
            guard await context.ensureForeground() else { return ToolFailure(.requiresForeground, "Permission must be granted with Oko on screen.") }
            let granted: Bool
            if type == .event {
                granted = (try? await context.eventStore.requestFullAccessToEvents()) ?? false
            } else {
                granted = (try? await context.eventStore.requestFullAccessToReminders()) ?? false
            }
            return granted ? nil : ToolFailure(.permissionDenied, type == .event ? "Calendar access is off." : "Reminders access is off.")
        default:
            return ToolFailure(.permissionDenied, type == .event ? "Calendar access is off." : "Reminders access is off.")
        }
    }

    /// Calendars (or reminder lists) the user allowed in settings (all, until customized).
    static func allowedCalendars(_ type: EKEntityType, context: ToolContext) -> [EKCalendar] {
        let all = context.eventStore.calendars(for: type)
        let allowed = type == .event ? context.settings.allowedCalendarIds : context.settings.allowedReminderListIds
        guard let allowed else { return all }
        return all.filter { allowed.contains($0.calendarIdentifier) }
    }

    /// The default target for new items.
    static func defaultCalendar(_ type: EKEntityType, context: ToolContext) -> EKCalendar? {
        let allowed = allowedCalendars(type, context: context).filter(\.allowsContentModifications)
        let storedId = type == .event ? context.settings.defaultCalendarId : context.settings.defaultReminderListId
        if let storedId, let stored = allowed.first(where: { $0.calendarIdentifier == storedId }) { return stored }
        let system = type == .event ? context.eventStore.defaultCalendarForNewEvents : context.eventStore.defaultCalendarForNewReminders()
        if let system, allowed.contains(where: { $0.calendarIdentifier == system.calendarIdentifier }) { return system }
        return allowed.first
    }

    static func sameName(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespaces).compare(rhs.trimmingCharacters(in: .whitespaces), options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    static func contains(_ haystack: String?, _ needle: String) -> Bool {
        guard let haystack else { return false }
        return haystack.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Resolves a named, writable target calendar, or the default when `name` is nil.
    static func writableCalendar(named name: String?, type: EKEntityType, context: ToolContext) -> Result<EKCalendar, ToolFailure> {
        let allowed = allowedCalendars(type, context: context)
        let names = allowed.filter(\.allowsContentModifications).map(\.title)
        let listText = names.isEmpty ? "none" : names.joined(separator: ", ")
        if let name {
            guard let calendar = allowed.first(where: { sameName($0.title, name) }) else {
                return .failure(ToolFailure(.notFound, "No such \(type == .event ? "calendar" : "list"). Allowed: \(listText)."))
            }
            guard calendar.allowsContentModifications else {
                return .failure(ToolFailure(.notWritable, "That \(type == .event ? "calendar" : "list") is read-only. Writable: \(listText)."))
            }
            return .success(calendar)
        }
        guard let calendar = defaultCalendar(type, context: context) else {
            return .failure(ToolFailure(.notWritable, "No writable \(type == .event ? "calendar" : "list") is allowed in Oko's settings."))
        }
        return .success(calendar)
    }

    // MARK: Dates

    static func string(for date: Date, allDay: Bool) -> String {
        allDay ? LocalDateTime.dateString(from: date) : LocalDateTime.string(from: date)
    }

    /// `due` value for a reminder's components.
    static func dueString(_ components: DateComponents?) -> String? {
        guard let components, let year = components.year, let month = components.month, let day = components.day else { return nil }
        if let hour = components.hour {
            return String(format: "%04d-%02d-%02dT%02d:%02d", year, month, day, hour, components.minute ?? 0)
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func dueDate(_ components: DateComponents?) -> Date? {
        guard var components else { return nil }
        components.calendar = components.calendar ?? .current
        if components.hour == nil { components.hour = 0 }
        return Calendar.current.date(from: components)
    }

    /// EventKit priority → "none" | "low" | "medium" | "high".
    static func priorityName(_ priority: Int) -> String {
        switch priority {
        case 0: "none"
        case 1...4: "high"
        case 5: "medium"
        default: "low"
        }
    }

    static func priorityValue(_ name: String) -> Int? {
        switch name {
        case "none": 0
        case "high": 1
        case "medium": 5
        case "low": 9
        default: nil
        }
    }

    /// Finds the occurrence referenced by an `e#` handle.
    static func event(for ref: HandleTable.EventRef, context: ToolContext) -> EKEvent? {
        let predicate = context.eventStore.predicateForEvents(
            withStart: ref.occurrenceStart.addingTimeInterval(-60),
            end: ref.occurrenceStart.addingTimeInterval(86_400 * 2),
            calendars: nil
        )
        let match = context.eventStore.events(matching: predicate).first {
            $0.eventIdentifier == ref.eventIdentifier && abs($0.startDate.timeIntervalSince(ref.occurrenceStart)) < 1
        }
        return match ?? context.eventStore.event(withIdentifier: ref.eventIdentifier)
    }

    /// `fetchReminders(matching:)` as async. Nonisolated because EventKit calls the completion on a background queue.
    nonisolated static func fetchReminders(_ predicate: NSPredicate, store: EKEventStore) async -> [EKReminder] {
        await withCheckedContinuation { (continuation: CheckedContinuation<UncheckedBox<[EKReminder]>, Never>) in
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: UncheckedBox(reminders ?? []))
            }
        }.value
    }
}

/// A date or date-time input value.
struct WhenInput {
    let value: LocalDateTime

    init?(_ string: String?) {
        guard let string, let value = LocalDateTime.parse(string) else { return nil }
        self.value = value
    }

    var date: Date? { value.date() }
    var isDateOnly: Bool { value.isDateOnly }
}
