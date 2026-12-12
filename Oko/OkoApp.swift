//
//  OkoApp.swift
//  Oko
//
//  Created by Bartosz Kąkol on 29/10/2026.
//

import AppIntents
import AuthenticationServices
import OkoKit
import SwiftUI

@main
struct OkoApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let model = AppModel.shared

    init() {
        // App Intents (Action Button, Siri, Control, Live Activity) hand off to the session controller.
        AppDependencyManager.shared.add { AppSessionLauncher() as any SessionLauncher }
        ShortcutRunCoordinator.shared.purgeStaleInbox()
        MetricsSubscriber.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .onOpenURL { url in
                    // oko://shortcut-callback?run=…&status=…
                    ShortcutRunCoordinator.shared.handleCallback(url)
                }
                .task {
                    await model.deps.auth.checkAppleCredentialState()
                    await model.deps.loadVoices()
                    // Settings shows the model status, so learn it early.
                    if model.deps.settings.onboardingCompleted {
                        model.deps.speechAssets.prepareInBackground(for: model.deps.settings.assistantLanguage)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: ASAuthorizationAppleIDProvider.credentialRevokedNotification)) { _ in
                    Task { await model.deps.auth.checkAppleCredentialState() }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                model.session.sceneDidBecomeActive()
                Task { await model.deps.alarmBoard.refresh() }
            case .background:
                model.session.sceneDidEnterBackground()
                // Undo in the alarm list lasts only while the app is in front.
                model.deps.alarmBoard.commitDeletions()
            default: break
            }
        }
    }
}

/// Includes the intents declared in OkoKit (`StartListeningIntent`, `ToggleSessionIntent`).
struct OkoAppIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [OkoKitAppIntentsPackage.self] }
}

/// Siri phrases and the Action Button shortcut. English only: Siri has no Polish.
struct OkoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartListeningIntent(),
            phrases: [
                "\(.applicationName)",
                "Talk to \(.applicationName)",
                "Ask \(.applicationName)",
                "Start \(.applicationName)",
            ],
            shortTitle: "Talk to Oko",
            systemImageName: "eye"
        )
    }
}
