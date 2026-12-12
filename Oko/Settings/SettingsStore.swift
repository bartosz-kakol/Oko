import Foundation
import Observation
import OkoKit

/// Oko's assistant language (independent of the iOS UI language).
nonisolated enum AssistantLanguage: String, CaseIterable, Sendable, Identifiable, Codable {
    case pl
    case en

    var id: String { rawValue }

    /// Polish if the device prefers Polish, otherwise English.
    static var deviceDefault: AssistantLanguage {
        (Locale.preferredLanguages.first ?? "").lowercased().hasPrefix("pl") ? .pl : .en
    }

    /// Locale used for formatting confirmations.
    var formattingLocale: Locale { Locale(identifier: self == .pl ? "pl_PL" : "en_US") }

    /// The voice to ask for while the catalog hasn't loaded. Matches the proxy's default.
    var fallbackVoice: String { self == .pl ? "kasia" : "roger" }

    /// Display name in the language itself.
    var nativeName: String { self == .pl ? "Polski" : "English" }

    /// Flag emoji shown next to the name in the language list.
    var flag: String {
        switch self {
        case .pl: "🇵🇱"
        case .en: "🇺🇸"
        }
    }

    /// Speech recognition locale. English prefers the user's own `en_*` variant.
    var preferredRecognitionLocales: [Locale] {
        switch self {
        case .pl:
            return [Locale(identifier: "pl_PL")]
        case .en:
            let english = Locale.preferredLanguages
                .filter { $0.lowercased().hasPrefix("en") }
                .map { Locale(identifier: $0.replacingOccurrences(of: "-", with: "_")) }
            return english + [Locale(identifier: "en_US")]
        }
    }
}

/// What happens to other apps' audio (music, podcasts) while an Oko session runs.
nonisolated enum MusicDuringSession: String, CaseIterable, Sendable, Identifiable {
    /// Keeps playing at a lower volume.
    case duck
    /// Pauses, and is told it may resume when the session ends.
    case pause

    var id: String { rawValue }
}

/// The App Group `UserDefaults` settings. The only persisted settings.
@Observable
final class SettingsStore {
    private enum Key {
        static let schemaVersion = "settings.schemaVersion"
        static let onboardingCompleted = "onboarding.completed"
        static let assistantLanguage = "settings.assistantLanguage"
        static let voicePresetByLanguage = "settings.voicePresetByLanguage"
        static let spokenReplies = "settings.spokenReplies"
        static let allowedCalendarIds = "settings.allowedCalendarIds"
        static let defaultCalendarId = "settings.defaultCalendarId"
        static let allowedReminderListIds = "settings.allowedReminderListIds"
        static let defaultReminderListId = "settings.defaultReminderListId"
        static let accentTheme = "settings.accentTheme"
        static let expandIslandInBackground = "settings.expandIslandInBackground"
        static let enabledIntegrations = "settings.enabledIntegrations"
        static let defaultMusicProvider = "settings.defaultMusicProvider"
        static let writingSamples = "settings.writingSamples"
        static let musicDuringSession = "settings.musicDuringSession"
        static let autoFinishListening = "settings.autoFinishListening"
        static let autoFinishDelay = "settings.autoFinishDelay"
        static let lastLaunchedVersion = "app.lastLaunchedVersion"

        static let all = [
            schemaVersion, onboardingCompleted, assistantLanguage, voicePresetByLanguage, spokenReplies,
            allowedCalendarIds, defaultCalendarId, allowedReminderListIds, defaultReminderListId, accentTheme, expandIslandInBackground,
            enabledIntegrations, defaultMusicProvider, writingSamples, musicDuringSession, autoFinishListening, autoFinishDelay,
            lastLaunchedVersion,
        ]
    }

    @ObservationIgnored private let defaults: UserDefaults

    var onboardingCompleted: Bool { didSet { defaults.set(onboardingCompleted, forKey: Key.onboardingCompleted) } }
    /// Stored only when the user changes it; otherwise derived from the device.
    var assistantLanguage: AssistantLanguage {
        didSet { defaults.set(assistantLanguage.rawValue, forKey: Key.assistantLanguage) }
    }
    var voicePresetByLanguage: [String: String] { didSet { defaults.set(voicePresetByLanguage, forKey: Key.voicePresetByLanguage) } }
    var spokenReplies: Bool { didSet { defaults.set(spokenReplies, forKey: Key.spokenReplies) } }
    /// `nil` = all allowed (until the user customizes).
    var allowedCalendarIds: [String]? { didSet { defaults.set(allowedCalendarIds, forKey: Key.allowedCalendarIds) } }
    var defaultCalendarId: String? { didSet { defaults.set(defaultCalendarId, forKey: Key.defaultCalendarId) } }
    var allowedReminderListIds: [String]? { didSet { defaults.set(allowedReminderListIds, forKey: Key.allowedReminderListIds) } }
    var defaultReminderListId: String? { didSet { defaults.set(defaultReminderListId, forKey: Key.defaultReminderListId) } }
    var accentTheme: AccentTheme { didSet { defaults.set(accentTheme.rawValue, forKey: Key.accentTheme) } }
    /// Expands the Dynamic Island for a moment when Oko leaves the foreground mid-session.
    var expandIslandInBackground: Bool { didSet { defaults.set(expandIslandInBackground, forKey: Key.expandIslandInBackground) } }
    /// Integrations the user turned on. All are off by default.
    var enabledIntegrations: Set<IntegrationID> {
        didSet { defaults.set(enabledIntegrations.map(\.rawValue).sorted(), forKey: Key.enabledIntegrations) }
    }
    /// The music app for requests that don't name one. Used only while its integration is active.
    var defaultMusicProvider: MusicProvider { didSet { defaults.set(defaultMusicProvider.rawValue, forKey: Key.defaultMusicProvider) } }
    /// Up to `WritingStyle.maxSamples` samples of how the user writes, as typed. The model writes
    /// message text (and the input of shortcuts that ask for it) in their style.
    var writingSamples: [String] { didSet { defaults.set(writingSamples, forKey: Key.writingSamples) } }
    /// Ducks other audio by default, as Oko always did.
    var musicDuringSession: MusicDuringSession { didSet { defaults.set(musicDuringSession.rawValue, forKey: Key.musicDuringSession) } }
    /// Submits what was said once nothing new has been heard for `autoFinishDelay` seconds. On by default.
    var autoFinishListening: Bool { didSet { defaults.set(autoFinishListening, forKey: Key.autoFinishListening) } }
    /// Seconds without new words before listening finishes on its own, within `autoFinishDelayRange`.
    /// Clamped when read back, so an out-of-range value never takes effect.
    var autoFinishDelay: Int { didSet { defaults.set(autoFinishDelay, forKey: Key.autoFinishDelay) } }
    /// The app version whose launch was last handled by `WhatsNewCenter`: recorded at launch, or
    /// once its release notes were seen. `nil` until 1.1, which started recording it.
    var lastLaunchedVersion: String? { didSet { defaults.set(lastLaunchedVersion, forKey: Key.lastLaunchedVersion) } }

    init(defaults: UserDefaults = AppGroup.defaults, uiTestMode: Bool = false) {
        self.defaults = defaults
        if defaults.object(forKey: Key.schemaVersion) == nil {
            defaults.set(1, forKey: Key.schemaVersion)
        }
        onboardingCompleted = uiTestMode || defaults.bool(forKey: Key.onboardingCompleted)
        if uiTestMode {
            assistantLanguage = .en
        } else {
            assistantLanguage = defaults.string(forKey: Key.assistantLanguage).flatMap(AssistantLanguage.init(rawValue:)) ?? .deviceDefault
        }
        voicePresetByLanguage = defaults.dictionary(forKey: Key.voicePresetByLanguage) as? [String: String] ?? [:]
        spokenReplies = uiTestMode ? false : (defaults.object(forKey: Key.spokenReplies) as? Bool ?? true)
        allowedCalendarIds = defaults.stringArray(forKey: Key.allowedCalendarIds)
        defaultCalendarId = defaults.string(forKey: Key.defaultCalendarId)
        allowedReminderListIds = defaults.stringArray(forKey: Key.allowedReminderListIds)
        defaultReminderListId = defaults.string(forKey: Key.defaultReminderListId)
        accentTheme = defaults.string(forKey: Key.accentTheme).flatMap(AccentTheme.init(rawValue:)) ?? .default
        expandIslandInBackground = defaults.object(forKey: Key.expandIslandInBackground) as? Bool ?? true
        enabledIntegrations = Set((defaults.stringArray(forKey: Key.enabledIntegrations) ?? []).compactMap(IntegrationID.init(rawValue:)))
        defaultMusicProvider = defaults.string(forKey: Key.defaultMusicProvider).flatMap(MusicProvider.init(rawValue:)) ?? .appleMusic
        writingSamples = Array((defaults.stringArray(forKey: Key.writingSamples) ?? []).prefix(WritingStyle.maxSamples))
        musicDuringSession = defaults.string(forKey: Key.musicDuringSession).flatMap(MusicDuringSession.init(rawValue:)) ?? .duck
        autoFinishListening = defaults.object(forKey: Key.autoFinishListening) as? Bool ?? true
        autoFinishDelay = Self.clampedAutoFinishDelay(defaults.object(forKey: Key.autoFinishDelay) as? Int ?? Self.defaultAutoFinishDelay)
        lastLaunchedVersion = defaults.string(forKey: Key.lastLaunchedVersion)
    }

    static let autoFinishDelayRange = 2...6
    static let defaultAutoFinishDelay = 2

    static func clampedAutoFinishDelay(_ seconds: Int) -> Int {
        min(max(seconds, autoFinishDelayRange.lowerBound), autoFinishDelayRange.upperBound)
    }

    /// The samples a session sends: trimmed, without blanks.
    var effectiveWritingSamples: [String] { WritingStyle.normalized(writingSamples) }

    /// The effective voice preset for a language.
    func effectiveVoicePreset(for language: AssistantLanguage, catalog: VoiceCatalog?) -> String {
        let stored = voicePresetByLanguage[language.rawValue]
        guard let catalog else { return stored ?? language.fallbackVoice }
        if let stored, catalog.voices.contains(where: { $0.id == stored && $0.supports(language) }) { return stored }
        return catalog.defaults[language.rawValue] ?? language.fallbackVoice
    }

    /// Erases every settings key (account deletion / revoked credential).
    func wipe() {
        for key in Key.all { defaults.removeObject(forKey: key) }
        onboardingCompleted = false
        defaults.removeObject(forKey: Key.onboardingCompleted)
        assistantLanguage = .deviceDefault
        defaults.removeObject(forKey: Key.assistantLanguage)
        voicePresetByLanguage = [:]
        spokenReplies = true
        allowedCalendarIds = nil
        defaultCalendarId = nil
        allowedReminderListIds = nil
        defaultReminderListId = nil
        accentTheme = .default
        expandIslandInBackground = true
        enabledIntegrations = []
        defaultMusicProvider = .appleMusic
        writingSamples = []
        musicDuringSession = .duck
        autoFinishListening = true
        autoFinishDelay = Self.defaultAutoFinishDelay
        for key in Key.all { defaults.removeObject(forKey: key) }
        // Not a fresh install: after signing in again, this version's notes stay hidden.
        lastLaunchedVersion = AppVersion.current
    }
}
