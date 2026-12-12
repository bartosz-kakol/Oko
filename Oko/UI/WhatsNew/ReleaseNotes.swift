import Foundation
import Observation
import OkoKit

/// The features one version highlights in the "What's New" panel.
///
/// To announce a new version, add an entry to `all` (its strings go in Localizable.xcstrings with
/// Polish). A version without an entry, such as a bug-fix release, shows no panel.
struct ReleaseNotes: Identifiable {
    struct Feature: Identifiable {
        let systemImage: String
        let title: LocalizedStringResource
        let detail: LocalizedStringResource

        var id: String { systemImage }
    }

    let version: String
    let features: [Feature]

    var id: String { version }

    static let all: [ReleaseNotes] = [.v1_1, .v1_2]

    static func notes(for version: String) -> ReleaseNotes? {
        all.first { $0.version == version }
    }

    static let v1_1 = ReleaseNotes(version: "1.1", features: [
        Feature(
            systemImage: "bolt.fill",
            title: "Instant start",
            detail: "Oko is ready the moment you tap the microphone or keyboard button. No more waiting."
        ),
        Feature(
            systemImage: "music.note.list",
            title: "Spotify integration",
            detail: "Oko can now look up artists, albums, songs and playlists in Spotify, or open your Liked Songs. Turn it on in Settings › Integrations."
        ),
        Feature(
            systemImage: "text.quote",
            title: "Your writing style",
            detail: "Add a few of your own messages in Settings › Writing style, and the messages Oko writes for you will match your tone, punctuation and emoji."
        ),
    ])

    static let v1_2 = ReleaseNotes(version: "1.2", features: [
        Feature(
            systemImage: "alarm",
            title: "Your alarms at a glance",
            detail: "A badge in the top left shows how many alarms and timers Oko has set. Tap it to see them all."
        ),
        Feature(
            systemImage: "waveform.badge.checkmark",
            title: "Finishes when you do",
            detail: "Stop talking and Oko sends your request on its own after 2 seconds, no need to tap Stop. Change the wait or turn it off in Settings."
        ),
        Feature(
            systemImage: "car",
            title: "Bigger button in CarPlay",
            detail: "When your iPhone is connected to CarPlay, the microphone button stretches across the screen, so it's easier to hit while driving."
        ),
    ])
}

/// Decides once per launch whether to show release notes, and records when they were seen.
@Observable
final class WhatsNewCenter {
    /// The notes waiting to be shown, or `nil`.
    private(set) var pending: ReleaseNotes?
    /// Set by `-OkoShowWhatsNew`: shown right away, over onboarding too, and nothing is recorded.
    @ObservationIgnored let isForced: Bool
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let currentVersion: String

    init(settings: SettingsStore, config: AppConfig, currentVersion: String = AppVersion.current) {
        self.settings = settings
        self.currentVersion = currentVersion
        isForced = config.forcesWhatsNew
        if isForced {
            pending = ReleaseNotes.all.last
            return
        }
        // Demo mode fakes `onboardingCompleted` but shares the stored settings: leave them alone.
        guard !config.isUITestMode else { return }
        let version = WhatsNewPolicy.notesVersion(
            lastLaunched: settings.lastLaunchedVersion,
            current: currentVersion,
            onboardingCompleted: settings.onboardingCompleted,
            versionsWithNotes: ReleaseNotes.all.map(\.version)
        )
        pending = version.flatMap(ReleaseNotes.notes(for:))
        // With notes pending, the version is recorded only once they're seen, so quitting
        // before then shows them on the next launch.
        if pending == nil { settings.lastLaunchedVersion = currentVersion }
    }

    func markSeen() {
        guard pending != nil else { return }
        pending = nil
        if !isForced { settings.lastLaunchedVersion = currentVersion }
    }
}
