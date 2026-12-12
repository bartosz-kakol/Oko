import Foundation
import OkoKit
import UserNotifications

private let weekdayCodes = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

private func localeWeekday(_ code: String) -> Locale.Weekday? {
    switch code {
    case "mon": .monday
    case "tue": .tuesday
    case "wed": .wednesday
    case "thu": .thursday
    case "fri": .friday
    case "sat": .saturday
    case "sun": .sunday
    default: nil
    }
}

private func code(for weekday: Locale.Weekday) -> String {
    switch weekday {
    case .monday: "mon"
    case .tuesday: "tue"
    case .wednesday: "wed"
    case .thursday: "thu"
    case .friday: "fri"
    case .saturday: "sat"
    default: "sun"
    }
}

/// Calendar weekday number (1 = Sunday) for a code.
private func calendarWeekday(_ code: String) -> Int? {
    ["sun", "mon", "tue", "wed", "thu", "fri", "sat"].firstIndex(of: code).map { $0 + 1 }
}

// MARK: set_timer

struct SetTimerExecutor: ToolExecutor {
    struct Input: Decodable {
        let duration_seconds: Int
        let label: String?
    }

    let name = ToolName.setTimer

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            guard (1...86_400).contains(input.duration_seconds) else { return ToolFailure(.invalidArguments, "duration_seconds must be 1–86400.") }
            if let label = input.label, label.count > 40 { return ToolFailure(.invalidArguments, "label is longer than 40 characters.") }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        let strings = context.strings
        let title = input.label?.nilIfBlank ?? strings.string("alarm.timer_title")
        let firesAt = Date().addingTimeInterval(TimeInterval(input.duration_seconds))
        let confirmation = strings.format("tool.set_timer.confirmation", strings.duration(seconds: input.duration_seconds))
        let id = UUID()

        var mechanism = "alarmkit"
        var undo: UndoAction
        let handle: String
        if await context.alarms.authorize() {
            do {
                try await context.alarms.scheduleTimer(id: id, seconds: input.duration_seconds, title: title, metadata: OkoAlarmMetadata(kind: .timer, label: input.label))
            } catch {
                return .failure(call, ToolFailure(.internal, "AlarmKit could not schedule the timer."))
            }
            handle = context.handles.handle(for: .alarmKit(id))
            undo = .alarm(id)
        } else {
            guard await NotificationAlarmFallback.authorize() else {
                return .failure(call, ToolFailure(.permissionDenied, "Alarms and notifications are off."))
            }
            let identifier = NotificationAlarmFallback.prefix + id.uuidString
            do {
                try await NotificationAlarmFallback.schedule(
                    identifier: identifier, title: title,
                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(input.duration_seconds), repeats: false)
                )
            } catch {
                return .failure(call, ToolFailure(.internal, "The notification could not be scheduled."))
            }
            mechanism = "notification"
            handle = context.handles.handle(for: .notification(identifier))
            undo = .notification(identifier)
        }
        AlarmRegistry.shared.info[handleKey(undo)] = .init(kind: .timer, label: input.label, firesAt: firesAt, time: nil, repeatDays: nil)
        return .success(call, fields: [
            "id": .string(handle),
            "kind": "timer",
            "fires_at": .string(LocalDateTime.string(from: firesAt)),
            "mechanism": .string(mechanism),
        ], confirmation: confirmation, undo: undo)
    }
}

/// Registry key for an alarm reference.
func handleKey(_ undo: UndoAction) -> String {
    switch undo {
    case .alarm(let id): id.uuidString
    case .notification(let id): id
    case .event(let id), .reminder(let id): id
    }
}

// MARK: set_alarm

struct SetAlarmExecutor: ToolExecutor {
    struct Input: Decodable {
        let time: String
        let date: String?
        let `repeat`: [String]?
        let label: String?
    }

    let name = ToolName.setAlarm

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            guard LocalDateTime.parseTime(input.time) != nil else { return ToolFailure(.invalidArguments, "time must be HH:mm.") }
            if input.date != nil, !(input.repeat ?? []).isEmpty { return ToolFailure(.invalidArguments, "date and repeat are mutually exclusive.") }
            if let days = input.repeat {
                guard days.allSatisfy(weekdayCodes.contains), Set(days).count == days.count else {
                    return ToolFailure(.invalidArguments, "repeat must contain unique weekday codes.")
                }
            }
            if let date = input.date {
                guard let day = LocalDateTime.parse(date), day.isDateOnly else { return ToolFailure(.invalidArguments, "date must be YYYY-MM-DD.") }
                guard let fire = fireDate(input), fire > Date() else { return ToolFailure(.invalidArguments, "The alarm time is in the past.") }
            }
            if let label = input.label, label.count > 40 { return ToolFailure(.invalidArguments, "label is longer than 40 characters.") }
            return nil
        } catch {
            return error
        }
    }

    /// The next fire date for the result and the notification fallback.
    func fireDate(_ input: Input) -> Date? {
        guard let (hour, minute) = LocalDateTime.parseTime(input.time) else { return nil }
        let calendar = Calendar.current
        if let date = input.date, case .date(let y, let m, let d)? = LocalDateTime.parse(date) {
            return calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour, minute: minute))
        }
        if let days = input.repeat, !days.isEmpty {
            return days.compactMap(calendarWeekday).compactMap { weekday in
                calendar.nextDate(after: Date(), matching: DateComponents(hour: hour, minute: minute, weekday: weekday), matchingPolicy: .nextTime)
            }.min()
        }
        return calendar.nextDate(after: Date(), matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        guard let input = try? call.decode(Input.self), let (hour, minute) = LocalDateTime.parseTime(input.time), let fire = fireDate(input) else {
            return .failure(call, ToolFailure(.invalidArguments))
        }
        let strings = context.strings
        let title = input.label?.nilIfBlank ?? strings.string("alarm.alarm_title")
        let days = input.repeat ?? []
        var confirmation = strings.format("tool.set_alarm.confirmation", strings.time(fire))
        if !days.isEmpty { confirmation += " · " + strings.repeatDescription(days) }
        let id = UUID()

        var mechanism = "alarmkit"
        let undo: UndoAction
        let handle: String
        if await context.alarms.authorize() {
            let spec: AlarmScheduleSpec = input.date != nil
                ? .fixed(fire)
                : .relative(hour: hour, minute: minute, weekdays: days.compactMap(localeWeekday))
            do {
                try await context.alarms.scheduleAlarm(id: id, schedule: spec, title: title, metadata: OkoAlarmMetadata(kind: .alarm, label: input.label))
            } catch {
                return .failure(call, ToolFailure(.internal, "AlarmKit could not schedule the alarm."))
            }
            handle = context.handles.handle(for: .alarmKit(id))
            undo = .alarm(id)
        } else {
            guard await NotificationAlarmFallback.authorize() else {
                return .failure(call, ToolFailure(.permissionDenied, "Alarms and notifications are off."))
            }
            let identifier = NotificationAlarmFallback.prefix + id.uuidString
            do {
                if days.isEmpty {
                    let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                    try await NotificationAlarmFallback.schedule(identifier: identifier, title: title, trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
                } else {
                    // One repeating request per weekday, sharing the identifier prefix.
                    for (index, day) in days.enumerated() {
                        guard let weekday = calendarWeekday(day) else { continue }
                        let components = DateComponents(hour: hour, minute: minute, weekday: weekday)
                        let requestId = index == 0 ? identifier : "\(identifier).\(day)"
                        try await NotificationAlarmFallback.schedule(identifier: requestId, title: title, trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: true))
                    }
                }
            } catch {
                return .failure(call, ToolFailure(.internal, "The notification could not be scheduled."))
            }
            mechanism = "notification"
            handle = context.handles.handle(for: .notification(identifier))
            undo = .notification(identifier)
        }
        AlarmRegistry.shared.info[handleKey(undo)] = .init(kind: .alarm, label: input.label, firesAt: fire, time: input.time, repeatDays: days.isEmpty ? nil : days)
        var fields: [String: JSONValue] = [
            "id": .string(handle),
            "kind": "alarm",
            "time": .string(input.time),
            "mechanism": .string(mechanism),
        ]
        if let date = input.date { fields["date"] = .string(date) }
        if !days.isEmpty { fields["repeat"] = .array(days.map(JSONValue.string)) }
        return .success(call, fields: fields, confirmation: confirmation, undo: undo)
    }
}

// MARK: list_alarms

struct ListAlarmsExecutor: ToolExecutor {
    let name = ToolName.listAlarms

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? { nil }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        var items: [JSONValue] = []
        for alarm in context.alarms.alarms() {
            let info = AlarmRegistry.shared.info[alarm.id.uuidString]
            var item: [String: JSONValue] = [
                "id": .string(context.handles.handle(for: .alarmKit(alarm.id))),
                "kind": .string(alarm.isTimer ? "timer" : "alarm"),
                "state": .string(alarm.state.rawValue),
            ]
            if let label = info?.label { item["label"] = .string(label) }
            if let firesAt = info?.firesAt, alarm.isTimer || info?.repeatDays == nil {
                item["fires_at"] = .string(LocalDateTime.string(from: firesAt))
            }
            switch alarm.schedule {
            case .fixed(let date):
                item["fires_at"] = .string(LocalDateTime.string(from: date))
                item["time"] = .string(LocalDateTime.timeString(from: date))
            case .relative(let hour, let minute, let weekdays):
                item["time"] = .string(String(format: "%02d:%02d", hour, minute))
                if !weekdays.isEmpty { item["repeat"] = .array(weekdays.map { .string(code(for: $0)) }) }
            case nil:
                break
            }
            items.append(.object(item))
        }
        for request in await NotificationAlarmFallback.pending() {
            // Extra weekday requests of one repeating alarm share the base identifier.
            let base = request.identifier.split(separator: ".").prefix(3).joined(separator: ".")
            guard base == request.identifier else { continue }
            let info = AlarmRegistry.shared.info[request.identifier]
            var item: [String: JSONValue] = [
                "id": .string(context.handles.handle(for: .notification(request.identifier))),
                "kind": .string(info?.kind.rawValue ?? (request.trigger is UNTimeIntervalNotificationTrigger ? "timer" : "alarm")),
                "state": "scheduled",
            ]
            if let label = info?.label { item["label"] = .string(label) }
            if let trigger = request.trigger as? UNTimeIntervalNotificationTrigger, let next = trigger.nextTriggerDate() {
                item["fires_at"] = .string(LocalDateTime.string(from: next))
            } else if let trigger = request.trigger as? UNCalendarNotificationTrigger, let next = trigger.nextTriggerDate() {
                item["fires_at"] = .string(LocalDateTime.string(from: next))
                item["time"] = .string(LocalDateTime.timeString(from: next))
            }
            if let days = info?.repeatDays { item["repeat"] = .array(days.map(JSONValue.string)) }
            items.append(.object(item))
        }
        return fitList(items, key: "items", call: call) { _ in nil }
    }
}

// MARK: cancel_alarm

struct CancelAlarmExecutor: ToolExecutor {
    struct Input: Decodable { let alarm_id: String }

    let name = ToolName.cancelAlarm

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            _ = try call.decode(Input.self)
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        guard let input = try? call.decode(Input.self), let ref = context.handles.alarm(input.alarm_id) else {
            return .failure(call, ToolFailure(.notFound, "Unknown alarm id."))
        }
        let strings = context.strings
        var isTimer = false
        switch ref {
        case .alarmKit(let id):
            let snapshot = context.alarms.alarms().first { $0.id == id }
            guard let snapshot else {
                context.handles.removeAlarm(input.alarm_id)
                return .failure(call, ToolFailure(.notFound, "The alarm no longer exists."))
            }
            isTimer = snapshot.isTimer
            do {
                if snapshot.state == .alerting {
                    try context.alarms.stop(id: id)
                } else {
                    try context.alarms.cancel(id: id)
                }
            } catch {
                return .failure(call, ToolFailure(.internal, "AlarmKit could not cancel the alarm."))
            }
        case .notification(let identifier):
            isTimer = AlarmRegistry.shared.info[identifier]?.kind == .timer
            for request in await NotificationAlarmFallback.pending() where request.identifier.hasPrefix(identifier) {
                NotificationAlarmFallback.remove(request.identifier)
            }
            NotificationAlarmFallback.remove(identifier)
        }
        context.handles.removeAlarm(input.alarm_id)
        let confirmation = strings.string(isTimer ? "tool.cancel_alarm.timer" : "tool.cancel_alarm.alarm")
        return .success(call, fields: ["id": .string(input.alarm_id)], confirmation: confirmation)
    }
}

extension String {
    /// `nil` for empty or whitespace-only strings.
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
