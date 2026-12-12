import EventKit
import Foundation
import OkoKit

// MARK: list_calendars

struct ListCalendarsExecutor: ToolExecutor {
    let name = ToolName.listCalendars

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? { nil }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        let eventFailure = await EventKitSupport.ensureAccess(.event, context: context)
        let reminderFailure = await EventKitSupport.ensureAccess(.reminder, context: context)
        if let eventFailure, reminderFailure != nil { return .failure(call, eventFailure) }

        var calendars: [JSONValue] = []
        if eventFailure == nil {
            let defaultId = EventKitSupport.defaultCalendar(.event, context: context)?.calendarIdentifier
            calendars = EventKitSupport.allowedCalendars(.event, context: context).map { calendar in
                .object([
                    "name": .string(calendar.title),
                    "is_default": .bool(calendar.calendarIdentifier == defaultId),
                    "writable": .bool(calendar.allowsContentModifications),
                ])
            }
        }
        var lists: [JSONValue] = []
        if reminderFailure == nil {
            let defaultId = EventKitSupport.defaultCalendar(.reminder, context: context)?.calendarIdentifier
            lists = EventKitSupport.allowedCalendars(.reminder, context: context).map { list in
                .object(["name": .string(list.title), "is_default": .bool(list.calendarIdentifier == defaultId)])
            }
        }
        return .success(call, fields: ["calendars": .array(calendars), "reminder_lists": .array(lists)],
                        disclosure: Disclosure(summary: String(localized: "Shared: calendar and list names"), payloadJSON: ""))
    }
}

// MARK: query_events

struct QueryEventsExecutor: ToolExecutor {
    struct Input: Decodable {
        let from: String
        let to: String
        let text: String?
        let calendar: String?
    }

    let name = ToolName.queryEvents
    static let maxResults = 25

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            guard let from = WhenInput(input.from)?.date, let to = WhenInput(input.to)?.date else {
                return ToolFailure(.invalidArguments, "from and to must be YYYY-MM-DD or YYYY-MM-DDTHH:mm.")
            }
            guard to > from else { return ToolFailure(.invalidArguments, "to must be after from.") }
            guard to.timeIntervalSince(from) <= 62 * 86_400 + 3_600 else { return ToolFailure(.invalidArguments, "The range is longer than 62 days.") }
            if let text = input.text, text.count > 100 { return ToolFailure(.invalidArguments, "text is longer than 100 characters.") }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await EventKitSupport.ensureAccess(.event, context: context) { return .failure(call, failure) }
        guard let input = try? call.decode(Input.self), let from = WhenInput(input.from)?.date, let to = WhenInput(input.to)?.date else {
            return .failure(call, ToolFailure(.invalidArguments))
        }
        var calendars = EventKitSupport.allowedCalendars(.event, context: context)
        if let name = input.calendar {
            calendars = calendars.filter { EventKitSupport.sameName($0.title, name) }
            if calendars.isEmpty {
                let names = EventKitSupport.allowedCalendars(.event, context: context).map(\.title).joined(separator: ", ")
                return .failure(call, ToolFailure(.notFound, "No such calendar. Allowed: \(names)."))
            }
        }
        guard !calendars.isEmpty else { return .success(call, fields: ["events": [], "truncated": false]) }

        let predicate = context.eventStore.predicateForEvents(withStart: from, end: to, calendars: calendars)
        var events = context.eventStore.events(matching: predicate)
        if let text = input.text?.nilIfBlank {
            events = events.filter { EventKitSupport.contains($0.title, text) || EventKitSupport.contains($0.location, text) }
        }
        events.sort { $0.startDate < $1.startDate }
        let truncated = events.count > Self.maxResults
        let items: [JSONValue] = events.prefix(Self.maxResults).map { event in
            let handle = context.handles.handle(for: .init(eventIdentifier: event.eventIdentifier, occurrenceStart: event.startDate))
            var item: [String: JSONValue] = [
                "id": .string(handle),
                "title": .string(event.title ?? ""),
                "start": .string(EventKitSupport.string(for: event.startDate, allDay: event.isAllDay)),
                "end": .string(EventKitSupport.string(for: event.endDate, allDay: event.isAllDay)),
                "all_day": .bool(event.isAllDay),
                "calendar": .string(event.calendar.title),
            ]
            if let location = event.location?.nilIfBlank { item["location"] = .string(location) }
            return .object(item)
        }
        let range = (from..<max(from.addingTimeInterval(1), to.addingTimeInterval(-1)))
            .formatted(Date.IntervalFormatStyle(date: .abbreviated, time: .omitted))
        return fitList(items, key: "events", extra: ["truncated": .bool(truncated)], call: call) { count in
            Disclosure(summary: String(localized: "Shared: \(count) events (\(range))"), payloadJSON: "")
        }
    }
}

// MARK: create_event

struct CreateEventExecutor: ToolExecutor {
    struct Input: Decodable {
        let title: String
        let start: String
        let end: String?
        let all_day: Bool?
        let location: String?
        let notes: String?
        let calendar: String?
    }

    let name = ToolName.createEvent

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            guard (1...200).contains(input.title.count) else { return ToolFailure(.invalidArguments, "title must be 1–200 characters.") }
            guard let start = WhenInput(input.start) else { return ToolFailure(.invalidArguments, "start must be a date or date-time.") }
            if let endText = input.end {
                guard let end = WhenInput(endText)?.date, let startDate = start.date, end >= startDate else {
                    return ToolFailure(.invalidArguments, "end must be a valid date not before start.")
                }
            }
            if (input.location?.count ?? 0) > 200 || (input.notes?.count ?? 0) > 1000 {
                return ToolFailure(.invalidArguments, "location or notes are too long.")
            }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await EventKitSupport.ensureAccess(.event, context: context) { return .failure(call, failure) }
        guard let input = try? call.decode(Input.self), let start = WhenInput(input.start), let startDate = start.date else {
            return .failure(call, ToolFailure(.invalidArguments))
        }
        let calendar: EKCalendar
        switch EventKitSupport.writableCalendar(named: input.calendar, type: .event, context: context) {
        case .success(let value): calendar = value
        case .failure(let failure): return .failure(call, failure)
        }

        let allDay = input.all_day ?? start.isDateOnly
        var endDate: Date
        if let end = WhenInput(input.end)?.date {
            endDate = end
            if allDay, WhenInput(input.end)?.isDateOnly == true {
                // An all-day end date is inclusive for the model; EventKit wants the day's end.
                endDate = Calendar.current.date(byAdding: .day, value: 1, to: end)?.addingTimeInterval(-1) ?? end
            }
        } else if allDay {
            endDate = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: startDate))?.addingTimeInterval(-1) ?? startDate
        } else {
            endDate = startDate.addingTimeInterval(3_600)
        }

        let event = EKEvent(eventStore: context.eventStore)
        event.title = input.title
        event.startDate = allDay ? Calendar.current.startOfDay(for: startDate) : startDate
        event.endDate = endDate
        event.isAllDay = allDay
        event.location = input.location?.nilIfBlank
        event.notes = input.notes?.nilIfBlank
        event.calendar = calendar
        do {
            try context.eventStore.save(event, span: .thisEvent, commit: true)
        } catch {
            return .failure(call, ToolFailure(.internal, "The event could not be saved."))
        }

        let strings = context.strings
        let handle = context.handles.handle(for: .init(eventIdentifier: event.eventIdentifier, occurrenceStart: event.startDate))
        let confirmation = strings.format("tool.create_event.confirmation", input.title, strings.when(event.startDate, allDay: allDay))
        return .success(call, fields: [
            "id": .string(handle),
            "title": .string(input.title),
            "start": .string(EventKitSupport.string(for: event.startDate, allDay: allDay)),
            "end": .string(EventKitSupport.string(for: event.endDate, allDay: allDay)),
            "all_day": .bool(allDay),
            "calendar": .string(calendar.title),
        ], confirmation: confirmation, undo: .event(event.eventIdentifier))
    }
}

// MARK: update_event

struct UpdateEventExecutor: ToolExecutor {
    struct Input: Decodable {
        let event_id: String
        let title: String?
        let start: String?
        let end: String?
        let all_day: Bool?
        let location: String?
        let notes: String?
        let calendar: String?
        let span: String?
    }

    let name = ToolName.updateEvent

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            if let title = input.title, !(1...200).contains(title.count) { return ToolFailure(.invalidArguments, "title must be 1–200 characters.") }
            if input.start != nil, WhenInput(input.start) == nil { return ToolFailure(.invalidArguments, "start is not a valid date.") }
            if input.end != nil, WhenInput(input.end) == nil { return ToolFailure(.invalidArguments, "end is not a valid date.") }
            if let span = input.span, !["this", "future"].contains(span) { return ToolFailure(.invalidArguments, "span must be this or future.") }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await EventKitSupport.ensureAccess(.event, context: context) { return .failure(call, failure) }
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        guard let ref = context.handles.event(input.event_id), let event = EventKitSupport.event(for: ref, context: context) else {
            return .failure(call, ToolFailure(.notFound, "Unknown event id. Use query_events first."))
        }
        guard event.calendar.allowsContentModifications else {
            return .failure(call, ToolFailure(.notWritable, "The event's calendar is read-only."))
        }
        let strings = context.strings
        let oldTitle = event.title ?? ""
        let oldStart = event.startDate!, oldEnd = event.endDate!, oldAllDay = event.isAllDay
        let oldWhen = strings.when(oldStart, allDay: oldAllDay)

        // Compute the new values.
        let allDay = input.all_day ?? (WhenInput(input.start)?.isDateOnly ?? oldAllDay)
        var newStart = WhenInput(input.start)?.date ?? oldStart
        var newEnd: Date
        if let end = WhenInput(input.end)?.date {
            newEnd = end
        } else if input.start != nil {
            newEnd = newStart.addingTimeInterval(oldEnd.timeIntervalSince(oldStart)) // keep the duration
        } else {
            newEnd = oldEnd
        }
        if allDay {
            newStart = Calendar.current.startOfDay(for: newStart)
            if newEnd <= newStart { newEnd = newStart.addingTimeInterval(86_399) }
        }
        guard newEnd >= newStart else { return .failure(call, ToolFailure(.invalidArguments, "end must not be before start.")) }

        var newCalendar: EKCalendar?
        if let name = input.calendar {
            switch EventKitSupport.writableCalendar(named: name, type: .event, context: context) {
            case .success(let value): newCalendar = value
            case .failure(let failure): return .failure(call, failure)
            }
        }

        // Confirmation card: one line per changed field, "old → new".
        var lines = [oldTitle]
        if let title = input.title, title != oldTitle {
            lines.append(String(localized: "Title: \(oldTitle) → \(title)"))
        }
        if newStart != oldStart || newEnd != oldEnd || allDay != oldAllDay {
            lines.append(String(localized: "Time: \(oldWhen) → \(strings.when(newStart, allDay: allDay))"))
        }
        if let location = input.location, location != (event.location ?? "") {
            lines.append(String(localized: "Location: \(event.location ?? "–") → \(location)"))
        }
        if input.notes != nil {
            lines.append(String(localized: "Notes: changed"))
        }
        if let newCalendar, newCalendar.calendarIdentifier != event.calendar.calendarIdentifier {
            lines.append(String(localized: "Calendar: \(event.calendar.title) → \(newCalendar.title)"))
        }
        let approved = await context.presenter?.requestConfirmation(ConfirmationRequest(
            icon: .calendar, title: String(localized: "Change event?"), lines: lines,
            confirmTitle: String(localized: "Change"), destructive: false
        )) ?? false
        guard approved else { return .declined(call) }

        if let title = input.title { event.title = title }
        event.isAllDay = allDay
        event.startDate = newStart
        event.endDate = newEnd
        if let location = input.location { event.location = location.nilIfBlank }
        if let notes = input.notes { event.notes = notes.nilIfBlank }
        if let newCalendar { event.calendar = newCalendar }
        do {
            try context.eventStore.save(event, span: input.span == "future" ? .futureEvents : .thisEvent, commit: true)
        } catch {
            return .failure(call, ToolFailure(.internal, "The event could not be saved."))
        }
        let handle = context.handles.handle(for: .init(eventIdentifier: event.eventIdentifier, occurrenceStart: event.startDate))
        let title = event.title ?? oldTitle
        return .success(call, fields: [
            "id": .string(handle),
            "title": .string(title),
            "start": .string(EventKitSupport.string(for: event.startDate, allDay: allDay)),
            "end": .string(EventKitSupport.string(for: event.endDate, allDay: allDay)),
            "all_day": .bool(allDay),
            "calendar": .string(event.calendar.title),
        ], confirmation: strings.format("tool.update_event.confirmation", title))
    }
}

// MARK: delete_event

struct DeleteEventExecutor: ToolExecutor {
    struct Input: Decodable {
        let event_id: String
        let span: String?
    }

    let name = ToolName.deleteEvent

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            if let span = input.span, !["this", "future"].contains(span) { return ToolFailure(.invalidArguments, "span must be this or future.") }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await EventKitSupport.ensureAccess(.event, context: context) { return .failure(call, failure) }
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        guard let ref = context.handles.event(input.event_id), let event = EventKitSupport.event(for: ref, context: context) else {
            return .failure(call, ToolFailure(.notFound, "Unknown event id. Use query_events first."))
        }
        guard event.calendar.allowsContentModifications else {
            return .failure(call, ToolFailure(.notWritable, "The event's calendar is read-only."))
        }
        let strings = context.strings
        let title = event.title ?? ""
        let approved = await context.presenter?.requestConfirmation(ConfirmationRequest(
            icon: .calendar, title: String(localized: "Delete event?"),
            lines: ["\(title), \(strings.when(event.startDate, allDay: event.isAllDay))"],
            confirmTitle: String(localized: "Delete"), destructive: true
        )) ?? false
        guard approved else { return .declined(call) }
        do {
            try context.eventStore.remove(event, span: input.span == "future" ? .futureEvents : .thisEvent, commit: true)
        } catch {
            return .failure(call, ToolFailure(.internal, "The event could not be deleted."))
        }
        return .success(call, fields: ["id": .string(input.event_id)], confirmation: strings.format("tool.delete_event.confirmation", title))
    }
}
