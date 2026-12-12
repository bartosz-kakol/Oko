#if os(iOS)
import AppIntents
import Foundation

/// Where an activation came from.
public enum ActivationSource: String, Sendable {
    case inApp
    case intent
    case liveActivity
}

/// Implemented by the app and registered with `AppDependencyManager` at launch.
/// Intents defined here hand off to it so the listening flow is built once.
public protocol SessionLauncher: Sendable {
    /// Same code path as the in-app mic button (toggle semantics).
    func activate(source: ActivationSource) async
    /// Live Activity button: listening → stop and submit; otherwise end the session.
    func toggleFromLiveActivity() async
    /// Live Activity Confirm / Cancel for the confirmation with this id.
    func resolveConfirmation(id: String, approved: Bool) async
}

/// The single activation intent behind the Action Button, Siri, the Control, and the in-app button.
/// In v1 it always opens the app full-screen.
public struct StartListeningIntent: AppIntent {
    public static let title: LocalizedStringResource = "Talk to Oko"
    public static let description = IntentDescription("Start listening to a voice request.")
    public static let supportedModes: IntentModes = .foreground(.immediate)
    public static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Dependency private var launcher: any SessionLauncher

    public init() {}

    public func perform() async throws -> some IntentResult {
        // Returns before the session is up. Siri keeps the audio until the intent finishes (in
        // CarPlay its screen and audio stay up until then), so waiting here would leave Oko's own
        // audio activation waiting on Siri.
        let launcher = launcher
        Task { await launcher.activate(source: .intent) }
        return .result()
    }
}

/// The Live Activity "Stop" / "End" button. Runs in the app process without opening the app.
public struct ToggleSessionIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Stop or End Oko Session"
    public static let isDiscoverable = false

    @Dependency private var launcher: any SessionLauncher

    public init() {}

    public func perform() async throws -> some IntentResult {
        await launcher.toggleFromLiveActivity()
        return .result()
    }
}

/// The Live Activity "Confirm" / "Cancel" buttons. Runs in the app process without opening the app.
/// These buttons approve changes to personal data, so they never run on a locked phone.
public struct ResolveConfirmationIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Confirm or Cancel an Oko Action"
    public static let isDiscoverable = false
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Confirmation")
    public var confirmationId: String

    @Parameter(title: "Approved")
    public var approved: Bool

    @Dependency private var launcher: any SessionLauncher

    public init() {}

    public init(confirmationId: String, approved: Bool) {
        self.confirmationId = confirmationId
        self.approved = approved
    }

    public func perform() async throws -> some IntentResult {
        await launcher.resolveConfirmation(id: confirmationId, approved: approved)
        return .result()
    }
}

/// Lets the app and the widget extension include the intents declared in this package.
public struct OkoKitAppIntentsPackage: AppIntentsPackage {}
#endif
