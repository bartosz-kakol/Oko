import Contacts
import EventKit
import Foundation
import UIKit

/// Contextual vocabulary for speech recognition, collected on device only.
final class RecognitionHints {
    static let maxStrings = 500
    static let cacheLifetime: Duration = .seconds(600)

    private var cached: [String]?
    private var builtAt: ContinuousClock.Instant?

    /// Drop the cache (settings or mappings changed).
    func invalidate() {
        cached = nil
        builtAt = nil
    }

    /// Cached hints if still fresh.
    var fresh: [String]? {
        guard let cached, let builtAt, ContinuousClock.now - builtAt < Self.cacheLifetime else { return nil }
        return cached
    }

    /// Order: mappings, calendars, contacts (alphabetical). Capped at 500.
    func build(mappings: [ShortcutMapping], eventStore: EKEventStore, settings: SettingsStore) async -> [String] {
        if let fresh { return fresh }
        var hints: [String] = []
        var seen = Set<String>()
        func add(_ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, hints.count < Self.maxStrings, seen.insert(trimmed.lowercased()).inserted else { return }
            hints.append(trimmed)
        }

        for mapping in mappings { add(mapping.shortcutName) }

        if EKEventStore.authorizationStatus(for: .event) == .fullAccess {
            for calendar in eventStore.calendars(for: .event) where settings.allowedCalendarIds?.contains(calendar.calendarIdentifier) ?? true {
                add(calendar.title)
            }
        }
        if EKEventStore.authorizationStatus(for: .reminder) == .fullAccess {
            for calendar in eventStore.calendars(for: .reminder) where settings.allowedReminderListIds?.contains(calendar.calendarIdentifier) ?? true {
                add(calendar.title)
            }
        }

        // Contacts are skipped silently while protected data is unavailable (locked device).
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if (status == .authorized || status == .limited), UIApplication.shared.isProtectedDataAvailable {
            let names = await Self.contactNames()
            for name in names { add(name) }
        }

        cached = hints
        builtAt = .now
        return hints
    }

    nonisolated private static func contactNames() async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let store = CNContactStore()
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey] as [CNKeyDescriptor]
            let request = CNContactFetchRequest(keysToFetch: keys)
            var names = Set<String>()
            try? store.enumerateContacts(with: request) { contact, _ in
                let given = contact.givenName, family = contact.familyName
                if !given.isEmpty { names.insert(given) }
                if !family.isEmpty { names.insert(family) }
                if !contact.nickname.isEmpty { names.insert(contact.nickname) }
                if !given.isEmpty, !family.isEmpty { names.insert("\(given) \(family)") }
            }
            return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }.value
    }
}
