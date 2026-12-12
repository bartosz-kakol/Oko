import Foundation

/// Decides which "What's New" release notes to show at launch.
public nonisolated enum WhatsNewPolicy {
    /// The version whose notes to show, or `nil`.
    ///
    /// Shown only to someone who finished onboarding before this launch, so a first install never
    /// sees it. `lastLaunched` is `nil` after an update from a version that didn't record it (1.0).
    /// When several versions with notes were skipped, the newest of them is shown; a version
    /// without notes (a bug-fix release) shows nothing on its own.
    public static func notesVersion(
        lastLaunched: String?,
        current: String,
        onboardingCompleted: Bool,
        versionsWithNotes: [String]
    ) -> String? {
        guard onboardingCompleted else { return nil }
        return versionsWithNotes
            .filter { !isNewer($0, than: current) }
            .filter { version in lastLaunched.map { isNewer(version, than: $0) } ?? true }
            .max { isNewer($1, than: $0) }
    }

    /// Compares dotted version numbers numerically ("1.10" is newer than "1.9", "1.1" equals "1.1.0").
    public static func isNewer(_ version: String, than other: String) -> Bool {
        let lhs = components(version), rhs = components(other)
        for index in 0..<max(lhs.count, rhs.count) {
            let a = index < lhs.count ? lhs[index] : 0
            let b = index < rhs.count ? rhs[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    private static func components(_ version: String) -> [Int] {
        version.split(separator: ".").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
    }
}
