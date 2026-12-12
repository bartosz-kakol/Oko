import EventKit
import Foundation
import OkoKit

private func reminderJSON(_ reminder: EKReminder, context: ToolContext) -> JSONValue {
    var item: [String: JSONValue] = [
        "id": .string(context.handles.handle(forReminder: reminder.calendarItemIdentifier)),
        "title": .string(reminder.title ?? ""),
        "list": .string(reminder.calendar.title),
        "completed": .bool(reminder.isCompleted),
        "priority": .string(EventKitSupport.priorityName(reminder.priority)),
    ]
    if let due = EventKitSupport.dueString(reminder.dueDateComponents) { item["due"] = .string(due) }
    return .object(item)
}

private func dueComponents(_ when: WhenInput) -> DateComponents {
    var components = when.value.dateComponents
    components.calendar = Calendar.current
    components.timeZone = .current
    return components
}

private func findReminder(_ handle: String, context: ToolContext) -> EKReminder? {
    guard let identifier = context.handles.reminder(handle) else { return nil }
    return context.eventStore.calendarItem(withIdentifier: identifier) as? EKReminder
}

// MARK: query_reminders

struct QueryRemindersExecutor: ToolExecutor {
    struct Input: Decodable {
        let status: String?
        let list: String?
        let due_from: String?
        let due_to: String?
        let text: String?
    }

    let name = ToolName.queryReminders
    static let maxResults = 25

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            if let status = input.status, !["incomplete", "completed", "all"].contains(status) { return ToolFailure(.invalidArguments, "Unknown status.") }
            if input.due_from != nil, WhenInput(input.due_from) == nil { return ToolFailure(.invalidArguments, "due_from is not a valid date.") }
            if input.due_to != nil, WhenInput(input.due_to) == nil { return ToolFailure(.invalidArguments, "due_to is not a valid date.") }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await EventKitSupport.ensureAccess(.reminder, context: context) { return .failure(call, failure) }
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        var lists = EventKitSupport.allowedCalendars(.reminder, context: context)
        if let name = input.list {
            lists = lists.filter { EventKitSupport.sameName($0.title, name) }
            if lists.isEmpty {
                let names = EventKitSupport.allowedCalendars(.reminder, context: context).map(\.title).joined(separator: ", ")
                return .failure(call, ToolFailure(.notFound, "No such list. Allowed: \(names)."))
            }
        }
        guard !lists.isEmpty else { return .success(call, fields: ["reminders": [], "truncated": false]) }

        let from = WhenInput(input.due_from)?.date
        var to = WhenInput(input.due_to)?.date
        if let dueTo = WhenInput(input.due_to), dueTo.isDateOnly, let end = to {
            to = Calendar.current.date(byAdding: .day, value: 1, to: end)
        }
        let store = context.eventStore
        let status = input.status ?? "incomplete"
        let predicate: NSPredicate
        switch status {
        case "completed": predicate = store.predicateForCompletedReminders(withCompletionDateStarting: nil, ending: nil, calendars: lists)
        case "all": predicate = store.predicateForReminders(in: lists)
        default: predicate = store.predicateForIncompleteReminders(withDueDateStarting: from, ending: to, calendars: lists)
        }
        var reminders = await EventKitSupport.fetchReminders(predicate, store: store)
        if from != nil || to != nil {
            reminders = reminders.filter { reminder in
                guard let due = EventKitSupport.dueDate(reminder.dueDateComponents) else { return false }
                if let from, due < from { return false }
                if let to, due >= to { return false }
                return true
            }
        }
        if let text = input.text?.nilIfBlank {
            reminders = reminders.filter { EventKitSupport.contains($0.title, text) }
        }
        reminders.sort { lhs, rhs in
            let l = EventKitSupport.dueDate(lhs.dueDateComponents), r = EventKitSupport.dueDate(rhs.dueDateComponents)
            switch (l, r) {
            case let (l?, r?) where l != r: return l < r
            case (nil, _?): return false
            case (_?, nil): return true
            default: return (lhs.title ?? "").localizedCompare(rhs.title ?? "") == .orderedAscending
            }
        }
        let truncated = reminders.count > Self.maxResults
        let items = reminders.prefix(Self.maxResults).map { reminderJSON($0, context: context) }
        return fitList(Array(items), key: "reminders", extra: ["truncated": .bool(truncated)], call: call) { count in
            Disclosure(summary: String(localized: "Shared: \(count) reminders"), payloadJSON: "")
        }
    }
}

// MARK: create_reminder

struct CreateReminderExecutor: ToolExecutor {
    struct Input: Decodable {
        let title: String
        let due: String?
        let list: String?
        let notes: String?
        let priority: String?
    }

    let name = ToolName.createReminder

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            guard (1...200).contains(input.title.count) else { return ToolFailure(.invalidArguments, "title must be 1–200 characters.") }
            if input.due != nil, WhenInput(input.due) == nil { return ToolFailure(.invalidArguments, "due is not a valid date.") }
            if (input.notes?.count ?? 0) > 1000 { return ToolFailure(.invalidArguments, "notes are too long.") }
            if let priority = input.priority, EventKitSupport.priorityValue(priority) == nil { return ToolFailure(.invalidArguments, "Unknown priority.") }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await EventKitSupport.ensureAccess(.reminder, context: context) { return .failure(call, failure) }
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        let list: EKCalendar
        switch EventKitSupport.writableCalendar(named: input.list, type: .reminder, context: context) {
        case .success(let value): list = value
        case .failure(let failure): return .failure(call, failure)
        }
        let reminder = EKReminder(eventStore: context.eventStore)
        reminder.title = input.title
        reminder.calendar = list
        reminder.notes = input.notes?.nilIfBlank
        if let priority = input.priority.flatMap(EventKitSupport.priorityValue) { reminder.priority = priority }
        var whenText = ""
        if let due = WhenInput(input.due) {
            reminder.dueDateComponents = dueComponents(due)
            if !due.isDateOnly, let date = due.date {
                // A due time also gets an alarm, as in Reminders (Assumption A15).
                reminder.addAlarm(EKAlarm(absoluteDate: date))
            }
            if let date = due.date { whenText = ", " + context.strings.when(date, allDay: due.isDateOnly) }
        }
        do {
            try context.eventStore.save(reminder, commit: true)
        } catch {
            return .failure(call, ToolFailure(.internal, "The reminder could not be saved."))
        }
        let confirmation = context.strings.format("tool.create_reminder.confirmation", input.title) + whenText
        guard case .object(let fields) = reminderJSON(reminder, context: context) else { return .failure(call, ToolFailure(.internal)) }
        return .success(call, fields: fields, confirmation: confirmation, undo: .reminder(reminder.calendarItemIdentifier))
    }
}

// MARK: update_reminder

struct UpdateReminderExecutor: ToolExecutor {
    struct Input: Decodable {
        let reminder_id: String
        let title: String?
        let completed: Bool?
        let notes: String?
        let list: String?
        let priority: String?
    }

    let name = ToolName.updateReminder

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            if let title = input.title, !(1...200).contains(title.count) { return ToolFailure(.invalidArguments, "title must be 1–200 characters.") }
            if case .string(let due)? = call.input["due"], WhenInput(due) == nil { return ToolFailure(.invalidArguments, "due is not a valid date.") }
            if let priority = input.priority, EventKitSupport.priorityValue(priority) == nil { return ToolFailure(.invalidArguments, "Unknown priority.") }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await EventKitSupport.ensureAccess(.reminder, context: context) { return .failure(call, failure) }
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        guard let reminder = findReminder(input.reminder_id, context: context) else {
            return .failure(call, ToolFailure(.notFound, "Unknown reminder id. Use query_reminders first."))
        }
        let strings = context.strings
        let oldTitle = reminder.title ?? ""

        // `due`: absent = unchanged, null = clear, value = set.
        let dueChange: WhenInput??
        switch call.input["due"] {
        case nil: dueChange = .none
        case .null?: dueChange = .some(nil)
        case .string(let text)?: dueChange = .some(WhenInput(text))
        default: dueChange = .none
        }

        var newList: EKCalendar?
        if let name = input.list {
            switch EventKitSupport.writableCalendar(named: name, type: .reminder, context: context) {
            case .success(let value): newList = value
            case .failure(let failure): return .failure(call, failure)
            }
        }

        let onlyCompleting = input.completed == true && input.title == nil && dueChange == nil && input.notes == nil && newList == nil && input.priority == nil
        var lines = [oldTitle]
        if !onlyCompleting {
            if let title = input.title, title != oldTitle { lines.append(String(localized: "Title: \(oldTitle) → \(title)")) }
            if let change = dueChange {
                let old = EventKitSupport.dueDate(reminder.dueDateComponents).map { strings.when($0, allDay: reminder.dueDateComponents?.hour == nil) } ?? "–"
                let new = change.flatMap { when in when.date.map { strings.when($0, allDay: when.isDateOnly) } } ?? "–"
                lines.append(String(localized: "Due: \(old) → \(new)"))
            }
            if let completed = input.completed { lines.append(completed ? String(localized: "Mark as done") : String(localized: "Mark as not done")) }
            if input.notes != nil { lines.append(String(localized: "Notes: changed")) }
            if let newList { lines.append(String(localized: "List: \(reminder.calendar.title) → \(newList.title)")) }
            if let priority = input.priority { lines.append(String(localized: "Priority: \(priority)")) }
        }
        let approved = await context.presenter?.requestConfirmation(ConfirmationRequest(
            icon: .checklist,
            title: onlyCompleting ? String(localized: "Mark as done?") : String(localized: "Change reminder?"),
            lines: lines,
            confirmTitle: onlyCompleting ? String(localized: "Done") : String(localized: "Change"),
            destructive: false
        )) ?? false
        guard approved else { return .declined(call) }

        if let title = input.title { reminder.title = title }
        if let change = dueChange {
            reminder.alarms?.forEach { reminder.removeAlarm($0) }
            if let when = change {
                reminder.dueDateComponents = dueComponents(when)
                if !when.isDateOnly, let date = when.date { reminder.addAlarm(EKAlarm(absoluteDate: date)) }
            } else {
                reminder.dueDateComponents = nil
            }
        }
        if let completed = input.completed { reminder.isCompleted = completed }
        if let notes = input.notes { reminder.notes = notes.nilIfBlank }
        if let newList { reminder.calendar = newList }
        if let priority = input.priority.flatMap(EventKitSupport.priorityValue) { reminder.priority = priority }
        do {
            try context.eventStore.save(reminder, commit: true)
        } catch {
            return .failure(call, ToolFailure(.internal, "The reminder could not be saved."))
        }
        let title = reminder.title ?? oldTitle
        let confirmation = onlyCompleting
            ? strings.format("tool.update_reminder.done", title)
            : strings.format("tool.update_reminder.confirmation", title)
        guard case .object(let fields) = reminderJSON(reminder, context: context) else { return .failure(call, ToolFailure(.internal)) }
        return .success(call, fields: fields, confirmation: confirmation)
    }
}

// MARK: delete_reminder

struct DeleteReminderExecutor: ToolExecutor {
    struct Input: Decodable { let reminder_id: String }

    let name = ToolName.deleteReminder

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            _ = try call.decode(Input.self)
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await EventKitSupport.ensureAccess(.reminder, context: context) { return .failure(call, failure) }
        guard let input = try? call.decode(Input.self), let reminder = findReminder(input.reminder_id, context: context) else {
            return .failure(call, ToolFailure(.notFound, "Unknown reminder id. Use query_reminders first."))
        }
        let title = reminder.title ?? ""
        let approved = await context.presenter?.requestConfirmation(ConfirmationRequest(
            icon: .checklist, title: String(localized: "Delete reminder?"), lines: [title],
            confirmTitle: String(localized: "Delete"), destructive: true
        )) ?? false
        guard approved else { return .declined(call) }
        do {
            try context.eventStore.remove(reminder, commit: true)
        } catch {
            return .failure(call, ToolFailure(.internal, "The reminder could not be deleted."))
        }
        return .success(call, fields: ["id": .string(input.reminder_id)], confirmation: context.strings.format("tool.delete_reminder.confirmation", title))
    }
}
