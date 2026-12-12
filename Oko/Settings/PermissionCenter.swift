@preconcurrency import AlarmKit
import AVFoundation
import Contacts
import CoreLocation
import EventKit
import Foundation
@preconcurrency import MusicKit
import Observation
import Speech
import UIKit
import UserNotifications

/// Every permission Oko uses, with status and request.
@Observable
final class PermissionCenter: NSObject, CLLocationManagerDelegate {
    enum Kind: String, CaseIterable, Identifiable {
        case microphone, speech, alarms, notifications, calendars, reminders, contacts, location, music
        var id: String { rawValue }

        var title: LocalizedStringResource {
            switch self {
            case .microphone: "Microphone"
            case .speech: "Speech Recognition"
            case .alarms: "Alarms & Timers"
            case .notifications: "Notifications (timer fallback)"
            case .calendars: "Calendars"
            case .reminders: "Reminders"
            case .contacts: "Contacts"
            case .location: "Location"
            case .music: "Apple Music"
            }
        }

        var reason: LocalizedStringResource {
            switch self {
            case .microphone: "To hear your requests."
            case .speech: "To transcribe speech on this iPhone."
            case .alarms: "To set timers and alarms."
            case .notifications: "Used only if alarms are not allowed."
            case .calendars: "To read and add events when you ask."
            case .reminders: "To read and add reminders when you ask."
            case .contacts: "To call and message people by name."
            case .location: "To tell you where you are."
            case .music: "To play songs, albums, and playlists."
            }
        }

        var systemImage: String {
            switch self {
            case .microphone: "mic.fill"
            case .speech: "waveform"
            case .alarms: "alarm.fill"
            case .notifications: "bell.badge.fill"
            case .calendars: "calendar"
            case .reminders: "checklist"
            case .contacts: "person.crop.circle.fill"
            case .location: "location.fill"
            case .music: "music.note"
            }
        }
    }

    enum Status: Equatable {
        case notDetermined
        case granted
        case limited
        case denied
    }

    private(set) var statuses: [Kind: Status] = [:]
    @ObservationIgnored private let locationManager = CLLocationManager()
    @ObservationIgnored private var locationContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private let eventStore: EKEventStore

    init(eventStore: EKEventStore) {
        self.eventStore = eventStore
        super.init()
        locationManager.delegate = self
    }

    func status(_ kind: Kind) -> Status { statuses[kind] ?? .notDetermined }

    func refresh() async {
        var result: [Kind: Status] = [:]
        switch AVAudioApplication.shared.recordPermission {
        case .granted: result[.microphone] = .granted
        case .denied: result[.microphone] = .denied
        default: result[.microphone] = .notDetermined
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: result[.speech] = .granted
        case .notDetermined: result[.speech] = .notDetermined
        default: result[.speech] = .denied
        }
        switch AlarmManager.shared.authorizationState {
        case .authorized: result[.alarms] = .granted
        case .denied: result[.alarms] = .denied
        default: result[.alarms] = .notDetermined
        }
        let notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        switch notifications {
        case .authorized, .provisional, .ephemeral: result[.notifications] = .granted
        case .denied: result[.notifications] = .denied
        default: result[.notifications] = .notDetermined
        }
        result[.calendars] = Self.eventKitStatus(.event)
        result[.reminders] = Self.eventKitStatus(.reminder)
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: result[.contacts] = .granted
        case .limited: result[.contacts] = .limited
        case .notDetermined: result[.contacts] = .notDetermined
        default: result[.contacts] = .denied
        }
        switch locationManager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: result[.location] = .granted
        case .notDetermined: result[.location] = .notDetermined
        default: result[.location] = .denied
        }
        switch MusicAuthorization.currentStatus {
        case .authorized: result[.music] = .granted
        case .notDetermined: result[.music] = .notDetermined
        default: result[.music] = .denied
        }
        statuses = result
    }

    private static func eventKitStatus(_ type: EKEntityType) -> Status {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: .granted
        case .writeOnly: .limited
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    func request(_ kind: Kind) async {
        switch kind {
        case .microphone:
            _ = await AVAudioApplication.requestRecordPermission()
        case .speech:
            await Self.requestSpeech()
        case .alarms:
            _ = try? await Self.requestAlarms()
        case .notifications:
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        case .calendars:
            _ = try? await eventStore.requestFullAccessToEvents()
        case .reminders:
            _ = try? await eventStore.requestFullAccessToReminders()
        case .contacts:
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        case .location:
            guard locationManager.authorizationStatus == .notDetermined else { break }
            await withCheckedContinuation { continuation in
                locationContinuation = continuation
                locationManager.requestWhenInUseAuthorization()
            }
        case .music:
            _ = await MusicAuthorization.request()
        }
        await refresh()
    }

    /// Nonisolated so the handler isn't `@MainActor`; Speech calls it on a background queue.
    nonisolated private static func requestSpeech() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
        }
    }

    @concurrent nonisolated private static func requestAlarms() async throws -> Bool {
        try await AlarmManager.shared.requestAuthorization() == .authorized
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard self.locationManager.authorizationStatus != .notDetermined else { return }
            self.locationContinuation?.resume()
            self.locationContinuation = nil
        }
    }

    static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}
