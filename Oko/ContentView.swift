//
//  ContentView.swift
//  Oko
//
//  Created by Bartosz Kąkol on 29/10/2026.
//

import OkoKit
import SwiftUI

/// Root navigation: onboarding, blocking screens, or the session screen.
struct ContentView: View {
    let model: AppModel

    private var deps: AppDependencies { model.deps }
    private var session: SessionController { model.session }

    private var needsOnboarding: Bool { !deps.auth.isSignedIn || !deps.settings.onboardingCompleted }
    private var isUnsupported: Bool { !deps.config.isUITestMode && !deps.attest.isUsable }

    /// After an update, once onboarding is done, on the session screen and between sessions.
    private var showsWhatsNew: Bool {
        guard deps.whatsNew.pending != nil else { return false }
        if deps.whatsNew.isForced { return true }
        return !needsOnboarding && session.blocking == nil && !isUnsupported && !session.isSessionActive
    }

    var body: some View {
        Group {
            if needsOnboarding {
                OnboardingFlow(deps: deps)
            } else if let reason = session.blocking {
                BlockingScreen(reason: reason)
            } else if isUnsupported {
                BlockingScreen(reason: .unsupported)
            } else {
                SessionView(model: model)
            }
        }
        .sheet(isPresented: Binding(get: { showsWhatsNew }, set: { _ in })) {
            if let notes = deps.whatsNew.pending {
                // Only Continue marks the notes seen. A session starting closes the sheet, and it
                // comes back once the session ends.
                WhatsNewView(notes: notes) { deps.whatsNew.markSeen() }
                    .interactiveDismissDisabled()
                    .tint(deps.settings.accentTheme.tint)
                    .environment(\.accentTheme, deps.settings.accentTheme)
            }
        }
        .animation(.default, value: deps.auth.isSignedIn)
        .tint(deps.settings.accentTheme.tint)
        .environment(\.accentTheme, deps.settings.accentTheme)
        .sheet(isPresented: Binding(get: { session.showMicPermissionScreen }, set: { session.showMicPermissionScreen = $0 })) {
            MicrophonePermissionView()
                .presentationDetents([.medium])
        }
    }
}

/// "Account suspended" / "Device not supported".
struct BlockingScreen: View {
    let reason: BlockingReason

    var body: some View {
        ContentUnavailableView {
            Label(reason == .banned ? "Account suspended" : "Device not supported",
                  systemImage: reason == .banned ? "hand.raised.fill" : "exclamationmark.shield.fill")
        } description: {
            Text(reason == .banned
                 ? "Your account has been suspended."
                 : "This device can't verify the app's integrity, so Oko can't run here.")
        }
    }
}

/// Shown when microphone access is denied.
struct MicrophonePermissionView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "mic.slash.fill")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Oko needs microphone access.")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Allow the microphone in Settings to talk to Oko.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Open Settings") { PermissionCenter.openSettings() }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.onTint)
        }
        .padding()
    }
}

#Preview {
    BlockingScreen(reason: .unsupported)
}
