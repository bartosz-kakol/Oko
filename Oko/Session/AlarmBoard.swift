import Foundation
import Observation
import OkoKit
import os
import UserNotifications

/// One alarm or timer set by Oko, as the alarm list shows it.
struct AlarmListItem: Identifiable, Equatable {
    enum Source: Equatable {
        case alarmKit(UUID)
        /// The notification fallback's base identifier.
        case notification(String)
    }

    let source: Source
    let kind: OkoAlarmMetadata.Kind
    /// Known only for alarms set in this app run (AlarmKit returns no metadata).
    let label: String?
    let state: AlarmSnapshot.State
    /// The next time it goes off, when known.
    let nextFire: Date?
    /// Empty for one-off alarms and timers.
    let repeatDays: [Locale.Weekday]

    /// The `AlarmRegistry` key.
    var id: String {
        switch source {
        case .alarmKit(let id): id.uuidString
        case .notification(let identifier): identifier
        }
    }
}

/// The alarms and timers Oko has set, for the session screen's alarm button and list.
///
/// Deleting from the list only hides an alarm. The alarm is cancelled when the list closes or the
/// app goes to the background, so Undo works while the list is open.
@Observable
final class AlarmBoard {
    private(set) var items: [AlarmListItem] = []
    /// Hidden from `items` and not yet cancelled; the last one is the next Undo.
    private(set) var pendingDeletions: [AlarmListItem] = []

    @ObservationIgnored private let scheduler: any AlarmScheduling
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var wakeTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(scheduler: any AlarmScheduling) {
        self.scheduler = scheduler
        let updates = scheduler.updates()
        updatesTask = Task { [weak self] in
            for await _ in updates {
                await self?.refresh()
            }
        }
    }

    func refresh() async {
        generation += 1
        let current = generation
        var all = scheduler.alarms().map(Self.item(for:))
        all += await Self.notificationItems()
        guard current == generation else { return }

        // A deleted alarm that starts ringing while the list is still open is stopped at once.
        for item in all where item.state == .alerting && pendingDeletions.contains(where: { $0.id == item.id }) {
            cancel(item)
            pendingDeletions.removeAll { $0.id == item.id }
        }
        // Deleted alarms that went off meanwhile have nothing left to undo.
        pendingDeletions.removeAll { pending in !all.contains { $0.id == pending.id } }
        let hidden = Set(pendingDeletions.map(\.id))
        items = all.filter { !hidden.contains($0.id) }.sorted(by: Self.isOrderedBefore)
        scheduleWake(for: all)
    }

    func delete(_ item: AlarmListItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        pendingDeletions.append(items.remove(at: index))
    }

    func undoLastDeletion() {
        guard let item = pendingDeletions.popLast() else { return }
        items.append(item)
        items.sort(by: Self.isOrderedBefore)
    }

    /// Cancels the alarms deleted from the list.
    func commitDeletions() {
        guard !pendingDeletions.isEmpty else { return }
        let deletions = pendingDeletions
        pendingDeletions = []
        deletions.forEach(cancel)
        Log.session.info("Alarm list deleted \(deletions.count, privacy: .public) alarms")
        Task { await refresh() }
    }

    private func cancel(_ item: AlarmListItem) {
        switch item.source {
        case .alarmKit(let id):
            let isAlerting = scheduler.alarms().first { $0.id == id }?.state == .alerting
            do {
                if isAlerting { try scheduler.stop(id: id) } else { try scheduler.cancel(id: id) }
            } catch {
                Log.session.error("Alarm list could not cancel an alarm")
            }
        case .notification(let identifier):
            // A repeating alarm has one extra request per weekday after the first.
            let extra = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"].map { "\(identifier).\($0)" }
            NotificationAlarmFallback.remove(identifier)
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: extra)
        }
        AlarmRegistry.shared.info[item.id] = nil
    }

    /// Notification alarms send no updates, so look again once the next one has gone off.
    private func scheduleWake(for all: [AlarmListItem]) {
        wakeTask?.cancel()
        let next = all.filter { if case .notification = $0.source { true } else { false } }.compactMap(\.nextFire).min()
        guard let next else { return }
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow + 1)))
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    // MARK: Building items

    private static func isOrderedBefore(_ a: AlarmListItem, _ b: AlarmListItem) -> Bool {
        if (a.state == .alerting) != (b.state == .alerting) { return a.state == .alerting }
        switch (a.nextFire, b.nextFire) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return a.id < b.id
        }
    }

    private static func item(for snapshot: AlarmSnapshot) -> AlarmListItem {
        let info = AlarmRegistry.shared.info[snapshot.id.uuidString]
        var nextFire: Date?
        var days: [Locale.Weekday] = []
        switch snapshot.schedule {
        case .fixed(let date):
            nextFire = date
        case .relative(let hour, let minute, let weekdays):
            days = weekdays
            nextFire = nextDate(hour: hour, minute: minute, weekdays: weekdays.map(calendarWeekday))
        case nil:
            // A timer's end is known only while it counts down and was set in this app run.
            if snapshot.state == .countdown { nextFire = info?.firesAt }
        }
        return AlarmListItem(
            source: .alarmKit(snapshot.id), kind: snapshot.isTimer ? .timer : .alarm, label: info?.label,
            state: snapshot.state, nextFire: nextFire, repeatDays: days
        )
    }

    private static func notificationItems() async -> [AlarmListItem] {
        let requests = await NotificationAlarmFallback.pending()
        // Extra weekday requests of one repeating alarm share the base identifier.
        let groups = Dictionary(grouping: requests) { $0.identifier.split(separator: ".").prefix(3).joined(separator: ".") }
        return groups.compactMap { base, requests in
            guard requests.contains(where: { $0.identifier == base }) else { return nil }
            let info = AlarmRegistry.shared.info[base]
            let isTimer = requests.contains { $0.trigger is UNTimeIntervalNotificationTrigger }
            let calendarTriggers = requests.compactMap { $0.trigger as? UNCalendarNotificationTrigger }
            let nextFire = requests.compactMap { request -> Date? in
                switch request.trigger {
                case let trigger as UNTimeIntervalNotificationTrigger: trigger.nextTriggerDate()
                case let trigger as UNCalendarNotificationTrigger: trigger.nextTriggerDate()
                default: nil
                }
            }.min()
            let days = calendarTriggers.filter(\.repeats).compactMap { $0.dateComponents.weekday }.map(localeWeekday)
            return AlarmListItem(
                source: .notification(base), kind: info?.kind ?? (isTimer ? .timer : .alarm), label: info?.label,
                state: .scheduled, nextFire: nextFire, repeatDays: orderedWeek.filter(days.contains)
            )
        }
    }

    private static func nextDate(hour: Int, minute: Int, weekdays: [Int]) -> Date? {
        let calendar = Calendar.current
        let now = Date()
        guard !weekdays.isEmpty else {
            return calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
        }
        return weekdays.compactMap {
            calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, weekday: $0), matchingPolicy: .nextTime)
        }.min()
    }

    /// Monday first.
    static let orderedWeek: [Locale.Weekday] = [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday]

    /// Calendar weekday number (1 = Sunday).
    static func calendarWeekday(_ weekday: Locale.Weekday) -> Int {
        switch weekday {
        case .sunday: 1
        case .monday: 2
        case .tuesday: 3
        case .wednesday: 4
        case .thursday: 5
        case .friday: 6
        default: 7
        }
    }

    private static func localeWeekday(_ number: Int) -> Locale.Weekday {
        [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday][(number - 1 + 7) % 7]
    }
}
