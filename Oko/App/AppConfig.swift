import Foundation
import os

/// Build-time configuration exposed through Info.plist keys (populated from `Config/*.xcconfig`).
nonisolated struct AppConfig: Sendable {
    /// The proxy server's base URL (scheme + host [+ port]).
    let serverURL: URL?
    let appGroup: String
    let urlScheme: String
    let devAttestBypassToken: String?
    let privacyPolicyURL: URL?
    /// Debug-only demo mode (`-OkoUITestMode`): fake relay, fake speech, fake alarms.
    let isUITestMode: Bool
    /// Debug-only `-OkoShowWhatsNew`: shows the latest release notes at launch, over onboarding
    /// too, without reading or recording the launched version.
    let forcesWhatsNew: Bool
    /// Debug-only `-OkoCarPlay`: lays the session screen out as if CarPlay were connected.
    let forcesCarPlay: Bool

    static let current = AppConfig(bundle: .main, arguments: ProcessInfo.processInfo.arguments)

    init(bundle: Bundle, arguments: [String]) {
        func value(_ key: String) -> String? {
            guard let raw = bundle.object(forInfoDictionaryKey: key) as? String else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            // Unexpanded build settings or empty values count as missing.
            if trimmed.isEmpty || trimmed.contains("$(") { return nil }
            return trimmed
        }

        #if DEBUG
        let base = value("OkoServerURLOverride") ?? value("OkoServerURL")
        #else
        let base = value("OkoServerURL")
        #endif
        if let base, let url = URL(string: base), url.scheme != nil, url.host() != nil, !base.contains("YOUR_SERVER_HOST") {
            serverURL = url
        } else {
            serverURL = nil
        }
        appGroup = value("OkoAppGroup") ?? "group.pl.bartekk.Oko"
        urlScheme = value("OkoURLScheme") ?? "oko"
        privacyPolicyURL = value("OkoPrivacyPolicyURL").flatMap(URL.init(string:))
        #if DEBUG
        devAttestBypassToken = value("OkoDevAttestBypassToken")
        isUITestMode = arguments.contains("-OkoUITestMode")
        forcesWhatsNew = arguments.contains("-OkoShowWhatsNew")
        forcesCarPlay = arguments.contains("-OkoCarPlay")
        #else
        devAttestBypassToken = nil
        isUITestMode = false
        forcesWhatsNew = false
        forcesCarPlay = false
        #endif
    }

    /// True when the server URL was filled in.
    var isConfigured: Bool { serverURL != nil }

    /// Every proxy endpoint lives under `/v1`.
    var apiBaseURL: URL? { serverURL?.appending(path: "v1") }
}

/// The app's marketing version (`CFBundleShortVersionString`).
nonisolated enum AppVersion {
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
}

/// Unified logging. Never log transcripts, replies, tool data, or names.
nonisolated enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "pl.bartekk.Oko"
    static let session = Logger(subsystem: subsystem, category: "session")
    static let network = Logger(subsystem: subsystem, category: "network")
    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let tools = Logger(subsystem: subsystem, category: "tools")
    static let identity = Logger(subsystem: subsystem, category: "identity")
    static let metrics = Logger(subsystem: subsystem, category: "metrics")
}
