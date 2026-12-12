import AppIntents
import EventKit
import Foundation
import Observation
import os
import OkoKit

/// App-wide services. Created once at launch.
@Observable
final class AppDependencies {
    @ObservationIgnored let config: AppConfig
    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored let mappings: MappingStore
    @ObservationIgnored let auth: AuthService
    @ObservationIgnored let relay: RelayClient
    @ObservationIgnored let attest: AttestService
    @ObservationIgnored let chat: any ChatStreaming
    @ObservationIgnored let tts: any TTSConnecting
    @ObservationIgnored let speechInput: any SpeechInputting
    @ObservationIgnored let speechAssets = SpeechAssets()
    @ObservationIgnored let recognitionHints = RecognitionHints()
    @ObservationIgnored let eventStore: EKEventStore
    @ObservationIgnored let permissions: PermissionCenter
    @ObservationIgnored let lockMonitor = LockStateMonitor()
    @ObservationIgnored let carPlay: CarPlayRouteMonitor
    @ObservationIgnored let alarms: any AlarmScheduling
    @ObservationIgnored let alarmBoard: AlarmBoard
    @ObservationIgnored let router: ToolRouter
    @ObservationIgnored let shortcutRunner: ShortcutRunner
    @ObservationIgnored let whatsNew: WhatsNewCenter

    /// The voice catalog, kept in memory only for this app run.
    var voiceCatalog: VoiceCatalog?
    var voiceCatalogFailed = false
    /// Set after a `403 banned` in this app run.
    var isBanned = false

    init(config: AppConfig = .current) {
        self.config = config
        carPlay = CarPlayRouteMonitor(forced: config.forcesCarPlay)
        let eventStore = EKEventStore()
        self.eventStore = eventStore
        permissions = PermissionCenter(eventStore: eventStore)
        settings = SettingsStore(uiTestMode: config.isUITestMode)
        mappings = MappingStore()
        whatsNew = WhatsNewCenter(settings: settings, config: config)
        let auth = AuthService(config: config)
        self.auth = auth
        let relay = RelayClient(config: config, tokens: auth)
        self.relay = relay
        let attest = AttestService(config: config, relay: relay) { [auth] in await auth.userId }
        self.attest = attest
        shortcutRunner = ShortcutRunner(scheme: config.urlScheme)

        #if DEBUG
        if config.isUITestMode {
            chat = FakeChatClient()
            tts = FakeTTSConnector()
            speechInput = FakeSpeechInput()
            alarms = FakeAlarmScheduler()
            alarmBoard = AlarmBoard(scheduler: alarms)
            router = ToolRouter.standard(alarms: alarms)
            return
        }
        #endif
        chat = RelayChatClient(relay: relay, assertions: attest)
        tts = RelayTTSConnector(relay: relay, assertions: attest)
        speechInput = SpeechInput()
        alarms = AlarmKitScheduler()
        alarmBoard = AlarmBoard(scheduler: alarms)
        router = ToolRouter.standard(alarms: alarms)
    }

    /// `GET /voices` at launch and when Settings → Voice opens.
    func loadVoices() async {
        #if DEBUG
        if config.isUITestMode {
            voiceCatalog = FakeChatClient.demoCatalog
            return
        }
        #endif
        do {
            voiceCatalog = try await relay.voices()
            voiceCatalogFailed = false
        } catch {
            voiceCatalogFailed = true
            Log.network.info("Voices could not be loaded")
        }
    }

    /// Eager App Attest registration right after sign-in.
    func registerAttestationInBackground() {
        let attest = attest
        Task {
            do {
                try await attest.ensureAttestedKey()
            } catch {
                Log.identity.error("Eager attestation failed")
            }
        }
    }
}

/// Root object: dependencies + the session controller.
@Observable
final class AppModel {
    static let shared = AppModel()

    let deps: AppDependencies
    let session: SessionController

    private init() {
        deps = AppDependencies()
        session = SessionController(deps: deps)
        deps.auth.onSignIn = { [weak self] in
            self?.deps.registerAttestationInBackground()
        }
        deps.auth.onSignOut = { [weak self] wipe in
            guard let self else { return }
            self.session.endSession(playEarcon: false)
            if wipe {
                self.deps.settings.wipe()
                self.deps.mappings.wipe()
            }
            self.deps.recognitionHints.invalidate()
        }
    }
}

/// Registered with `AppDependencyManager` so App Intents reach the session controller.
nonisolated struct AppSessionLauncher: SessionLauncher {
    func activate(source: ActivationSource) async {
        await Self.activateOnMain(source)
    }

    func toggleFromLiveActivity() async {
        await Self.toggleOnMain()
    }

    func resolveConfirmation(id: String, approved: Bool) async {
        await Self.resolveConfirmationOnMain(id: id, approved: approved)
    }

    @MainActor private static func activateOnMain(_ source: ActivationSource) async {
        await AppModel.shared.session.handleActivation(source: source)
    }

    @MainActor private static func toggleOnMain() async {
        await AppModel.shared.session.toggleFromLiveActivity()
    }

    @MainActor private static func resolveConfirmationOnMain(id: String, approved: Bool) {
        AppModel.shared.session.resolveConfirmationFromLiveActivity(id: id, approved: approved)
    }
}
