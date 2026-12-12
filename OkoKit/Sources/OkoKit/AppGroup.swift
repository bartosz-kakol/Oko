import Foundation

/// App Group constants shared by the app and the widget extension.
public enum AppGroup {
    /// Read from the `OkoAppGroup` Info.plist key (populated from the xcconfig).
    public static let identifier: String = {
        if let value = Bundle.main.object(forInfoDictionaryKey: "OkoAppGroup") as? String,
           !value.isEmpty, !value.contains("$(") {
            return value
        }
        return "group.pl.bartekk.Oko"
    }()

    /// The shared settings store. Falls back to `.standard` if the group is not provisioned.
    public static var defaults: UserDefaults {
        UserDefaults(suiteName: identifier) ?? .standard
    }

    /// The shared container directory (falls back to Application Support when the group is missing).
    public static var containerURL: URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            return url
        }
        let fallback = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    public static var shortcutMappingsURL: URL { containerURL.appending(path: "shortcut-mappings.json") }
    public static var shortcutInboxURL: URL { containerURL.appending(path: "shortcut-inbox.json") }
}
