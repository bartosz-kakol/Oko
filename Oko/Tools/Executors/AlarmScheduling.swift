@preconcurrency import ActivityKit
@preconcurrency import AlarmKit
import Foundation
import OkoKit
import SwiftUI
import UserNotifications

nonisolated enum AlarmScheduleSpec: Sendable {
    case fixed(Date)
    case relative(hour: Int, minute: Int, weekdays: [Locale.Weekday])
}

nonisolated struct AlarmSnapshot: Sendable {
    enum State: String, Sendable { case scheduled, countdown, paused, alerting }
    let id: UUID
    let state: State
    let isTimer: Bool
    let schedule: AlarmScheduleSpec?
}

/// AlarmKit behind a protocol so the UI test mode can use a fake.
protocol AlarmScheduling: AnyObject {
    /// Requests AlarmKit authorization if needed. Returns true if authorized.
    func authorize() async -> Bool
    func scheduleTimer(id: UUID, seconds: Int, title: String, metadata: OkoAlarmMetadata) async throws
    func scheduleAlarm(id: UUID, schedule: AlarmScheduleSpec, title: String, metadata: OkoAlarmMetadata) async throws
    func alarms() -> [AlarmSnapshot]
    func cancel(id: UUID) throws
    func stop(id: UUID) throws
    /// Yields whenever the set of alarms or their states change.
    func updates() -> AsyncStream<Void>
}

/// Labels and fire dates of alarms set in this app run (AlarmKit does not return metadata).
/// In memory only.
final class AlarmRegistry {
    struct Info {
        let kind: OkoAlarmMetadata.Kind
        let label: String?
        let firesAt: Date?
        let time: String?
        let repeatDays: [String]?
    }

    static let shared = AlarmRegistry()
    var info: [String: Info] = [:]
}

final class AlarmKitScheduler: AlarmScheduling {
    private var manager: AlarmManager { .shared }

    func authorize() async -> Bool {
        switch manager.authorizationState {
        case .authorized: return true
        case .denied: return false
        case .notDetermined: return await Self.requestAuthorization()
        @unknown default: return false
        }
    }

    // AlarmManager is not Sendable: async calls go through @concurrent helpers that use the
    // shared instance directly instead of sending it across isolation domains.
    @concurrent nonisolated private static func requestAuthorization() async -> Bool {
        (try? await AlarmManager.shared.requestAuthorization()) == .authorized
    }

    @concurrent nonisolated private static func schedule(id: UUID, configuration: AlarmManager.AlarmConfiguration<OkoAlarmMetadata>) async throws {
        _ = try await AlarmManager.shared.schedule(id: id, configuration: configuration)
    }

    private func attributes(title: String, metadata: OkoAlarmMetadata, countdown: Bool) -> AlarmAttributes<OkoAlarmMetadata> {
        let alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title))
        let presentation: AlarmPresentation
        if countdown {
            presentation = AlarmPresentation(
                alert: alert,
                countdown: AlarmPresentation.Countdown(
                    title: LocalizedStringResource(stringLiteral: title),
                    pauseButton: AlarmButton(text: "Pause", textColor: .accentColor, systemImageName: "pause.fill")
                ),
                paused: AlarmPresentation.Paused(
                    title: "Paused",
                    resumeButton: AlarmButton(text: "Resume", textColor: .accentColor, systemImageName: "play.fill")
                )
            )
        } else {
            presentation = AlarmPresentation(alert: alert)
        }
        return AlarmAttributes(presentation: presentation, metadata: metadata, tintColor: .accentColor)
    }

    func scheduleTimer(id: UUID, seconds: Int, title: String, metadata: OkoAlarmMetadata) async throws {
        let configuration = AlarmManager.AlarmConfiguration<OkoAlarmMetadata>.timer(
            duration: TimeInterval(seconds),
            attributes: attributes(title: title, metadata: metadata, countdown: true)
        )
        try await Self.schedule(id: id, configuration: configuration)
    }

    func scheduleAlarm(id: UUID, schedule: AlarmScheduleSpec, title: String, metadata: OkoAlarmMetadata) async throws {
        let alarmSchedule: Alarm.Schedule
        switch schedule {
        case .fixed(let date):
            alarmSchedule = .fixed(date)
        case .relative(let hour, let minute, let weekdays):
            alarmSchedule = .relative(.init(
                time: .init(hour: hour, minute: minute),
                repeats: weekdays.isEmpty ? .never : .weekly(weekdays)
            ))
        }
        let configuration = AlarmManager.AlarmConfiguration<OkoAlarmMetadata>.alarm(
            schedule: alarmSchedule,
            attributes: attributes(title: title, metadata: metadata, countdown: false)
        )
        try await Self.schedule(id: id, configuration: configuration)
    }

    func alarms() -> [AlarmSnapshot] {
        let alarms = (try? manager.alarms) ?? []
        return alarms.map { alarm in
            let state: AlarmSnapshot.State
            switch alarm.state {
            case .countdown: state = .countdown
            case .paused: state = .paused
            case .alerting: state = .alerting
            default: state = .scheduled
            }
            var spec: AlarmScheduleSpec?
            switch alarm.schedule {
            case .fixed(let date):
                spec = .fixed(date)
            case .relative(let relative):
                var days: [Locale.Weekday] = []
                if case .weekly(let weekdays) = relative.repeats { days = weekdays }
                spec = .relative(hour: relative.time.hour, minute: relative.time.minute, weekdays: days)
            default:
                spec = nil
            }
            return AlarmSnapshot(id: alarm.id, state: state, isTimer: alarm.schedule == nil, schedule: spec)
        }
    }

    func cancel(id: UUID) throws { try manager.cancel(id: id) }
    func stop(id: UUID) throws { try manager.stop(id: id) }

    func updates() -> AsyncStream<Void> { Self.makeUpdates() }

    nonisolated private static func makeUpdates() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task {
                for await _ in AlarmManager.shared.alarmUpdates { continuation.yield() }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// In-memory scheduler for `-OkoUITestMode`. `-OkoUITestAlarms` starts it with two alarms and a timer.
final class FakeAlarmScheduler: AlarmScheduling {
    private var scheduled: [UUID: AlarmSnapshot] = [:] {
        didSet { for continuation in continuations.values { continuation.yield() } }
    }
    private var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]

    init(seeded: Bool = ProcessInfo.processInfo.arguments.contains("-OkoUITestAlarms")) {
        guard seeded else { return }
        let registry = AlarmRegistry.shared
        let workdays = UUID()
        scheduled[workdays] = AlarmSnapshot(id: workdays, state: .scheduled, isTimer: false,
                                            schedule: .relative(hour: 6, minute: 45, weekdays: [.monday, .tuesday, .wednesday, .thursday, .friday]))
        registry.info[workdays.uuidString] = .init(kind: .alarm, label: "Gym", firesAt: nil, time: "06:45", repeatDays: ["mon", "tue", "wed", "thu", "fri"])
        let once = UUID()
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.date(bySettingHour: 9, minute: 30, second: 0, of: Date()) ?? Date()) ?? Date()
        scheduled[once] = AlarmSnapshot(id: once, state: .scheduled, isTimer: false, schedule: .fixed(tomorrow))
        let timer = UUID()
        scheduled[timer] = AlarmSnapshot(id: timer, state: .countdown, isTimer: true, schedule: nil)
        registry.info[timer.uuidString] = .init(kind: .timer, label: "Pasta", firesAt: Date().addingTimeInterval(9 * 60), time: nil, repeatDays: nil)
    }

    func authorize() async -> Bool { true }

    func scheduleTimer(id: UUID, seconds: Int, title: String, metadata: OkoAlarmMetadata) async throws {
        scheduled[id] = AlarmSnapshot(id: id, state: .countdown, isTimer: true, schedule: nil)
    }

    func scheduleAlarm(id: UUID, schedule: AlarmScheduleSpec, title: String, metadata: OkoAlarmMetadata) async throws {
        scheduled[id] = AlarmSnapshot(id: id, state: .scheduled, isTimer: false, schedule: schedule)
    }

    func alarms() -> [AlarmSnapshot] { Array(scheduled.values) }
    func cancel(id: UUID) throws { scheduled[id] = nil }
    func stop(id: UUID) throws { scheduled[id] = nil }

    func updates() -> AsyncStream<Void> {
        let key = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        continuations[key] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[key] = nil }
        }
        return stream
    }
}

/// The time-sensitive notification fallback when AlarmKit is denied.
enum NotificationAlarmFallback {
    static let prefix = "oko.alarm."

    /// Requests notification authorization just in time. Returns false if denied.
    static func authorize() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        @unknown default: return false
        }
    }

    static func schedule(identifier: String, title: String, trigger: UNNotificationTrigger) async throws {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let content = UNMutableNotificationContent()
        content.title = title
        content.interruptionLevel = .timeSensitive
        content.sound = settings.criticalAlertSetting == .enabled ? .defaultCritical : .default
        try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }

    static func pending() async -> [UNNotificationRequest] {
        await UNUserNotificationCenter.current().pendingNotificationRequests().filter { $0.identifier.hasPrefix(prefix) }
    }

    static func remove(_ identifier: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}
