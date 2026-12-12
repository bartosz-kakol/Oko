import AuthenticationServices
import SwiftUI

/// First-run flow. Sign-in and the microphone are required.
struct OnboardingFlow: View {
    let deps: AppDependencies

    enum Step: Int, CaseIterable {
        case welcome, signIn, language, voice, microphone, optionalAccess, quickAccess
    }

    @State private var step: Step = .welcome

    var body: some View {
        VStack(spacing: 0) {
            ProgressView(value: Double(step.rawValue + 1), total: Double(Step.allCases.count))
                .padding(.horizontal)
                .padding(.top, 8)
                .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")

            Group {
                switch step {
                case .welcome: WelcomeStep { advance() }
                case .signIn: SignInStep(auth: deps.auth, config: deps.config) { advance() }
                case .language: LanguageStep(deps: deps) { advance() }
                case .voice: VoiceStep(deps: deps) { advance() }
                case .microphone: MicrophoneStep(permissions: permissionCenter) { advance() }
                case .optionalAccess: OptionalAccessStep(permissions: permissionCenter) { advance() }
                case .quickAccess: QuickAccessStep { deps.settings.onboardingCompleted = true }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)).combined(with: .opacity))
        }
        .animation(.default, value: step)
        .onAppear {
            // Resume after sign-in if the app was relaunched mid-onboarding.
            if deps.auth.isSignedIn, step.rawValue <= Step.signIn.rawValue { step = .language }
        }
        .onChange(of: deps.auth.isSignedIn) { _, signedIn in
            if !signedIn { step = .signIn }
        }
    }

    private var permissionCenter: PermissionCenter { deps.permissions }

    private func advance() {
        if let next = Step(rawValue: step.rawValue + 1) { step = next }
    }
}

/// A full-height onboarding page with a title, body, and bottom button.
struct OnboardingPage<Content: View, Footer: View>: View {
    let systemImage: String
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(spacing: 20) {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: systemImage)
                        .font(.system(size: 52))
                        .foregroundStyle(.tint)
                        .padding(.top, 32)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                    content
                }
                .padding(.horizontal, 24)
            }
            footer
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
        }
    }
}

private struct WelcomeStep: View {
    let onNext: () -> Void

    var body: some View {
        OnboardingPage(systemImage: "eye.fill", title: "Meet Oko") {
            Text("Oko is a voice assistant for your iPhone. Ask it to set timers and alarms, manage your calendar and reminders, call or message people, play music, and run your shortcuts.")
                .multilineTextAlignment(.center)
            Label("Your requests are processed by an AI service over the internet. Speech is transcribed on this iPhone.", systemImage: "network")
                .font(.callout)
                .foregroundStyle(.secondary)
        } footer: {
            Button(action: onNext) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.onTint)
            .controlSize(.large)
        }
    }
}

private struct SignInStep: View {
    let auth: AuthService
    let config: AppConfig
    let onNext: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        OnboardingPage(systemImage: "person.badge.key.fill", title: "Sign in") {
            Text("Oko uses Sign in with Apple to protect its service from abuse. Oko does not ask for your name or email.")
                .multilineTextAlignment(.center)
            if !config.isConfigured {
                Label("This build has no server configured. See REPORT.md.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if let message = auth.lastErrorMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        } footer: {
            if auth.isSignedIn {
                Button(action: onNext) {
                    Text("Continue").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.onTint)
                .controlSize(.large)
            } else if auth.isWorking {
                ProgressView()
                    .frame(height: 50)
            } else {
                SignInWithAppleButton(.signIn) { request in
                    auth.prepare(request)
                } onCompletion: { result in
                    Task {
                        await auth.handleAuthorization(result)
                        if auth.isSignedIn { onNext() }
                    }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: 50)
            }
        }
    }
}

private struct LanguageStep: View {
    let deps: AppDependencies
    let onNext: () -> Void

    var body: some View {
        OnboardingPage(systemImage: "character.bubble.fill", title: "Assistant language") {
            Text("Oko listens and replies in this language. The app's interface follows your iPhone language settings.")
                .multilineTextAlignment(.center)
            VStack(spacing: 0) {
                ForEach(AssistantLanguage.allCases) { language in
                    if language != AssistantLanguage.allCases.first { Divider() }
                    LanguageRow(language: language, settings: deps.settings)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 16)
                }
            }
            .background(.background.secondary, in: .rect(cornerRadius: 12))
            SpeechAssetStatusView(assets: deps.speechAssets)
        } footer: {
            Button(action: onNext) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.onTint)
            .controlSize(.large)
        }
        .task(id: deps.settings.assistantLanguage) {
            // Continuing is allowed while the model downloads.
            await deps.speechAssets.prepare(for: deps.settings.assistantLanguage)
        }
    }
}

/// One selectable assistant language: flag, native name, and a checkmark.
struct LanguageRow: View {
    let language: AssistantLanguage
    let settings: SettingsStore

    private var selected: Bool { settings.assistantLanguage == language }

    var body: some View {
        Button {
            settings.assistantLanguage = language
        } label: {
            HStack(spacing: 12) {
                Text(verbatim: language.flag)
                    .font(.title2)
                    .accessibilityHidden(true)
                Text(verbatim: language.nativeName)
                    .foregroundStyle(.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: selected) { _, now in now }
    }
}

struct SpeechAssetStatusView: View {
    let assets: SpeechAssets

    var body: some View {
        switch assets.status {
        case .installing(let progress):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: progress)
                Text("Downloading the speech model…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .installed:
            Label("Speech model ready", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        case .unsupported:
            Label("On-device speech recognition is not available for this language on this iPhone.", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.orange)
        case .failed:
            Label("The speech model could not be downloaded. Oko will retry.", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.orange)
        case .unknown:
            EmptyView()
        }
    }
}

private struct VoiceStep: View {
    let deps: AppDependencies
    let onNext: () -> Void

    var body: some View {
        OnboardingPage(systemImage: "speaker.wave.2.fill", title: "Voice") {
            Text("Choose how Oko sounds. You can change this later in Settings.")
                .multilineTextAlignment(.center)
            VoiceList(deps: deps)
                .frame(minHeight: 280)
        } footer: {
            Button(action: onNext) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.onTint)
            .controlSize(.large)
        }
    }
}

private struct MicrophoneStep: View {
    let permissions: PermissionCenter
    let onNext: () -> Void

    private var granted: Bool {
        permissions.status(.microphone) == .granted && permissions.status(.speech) != .notDetermined
    }

    var body: some View {
        OnboardingPage(systemImage: "mic.fill", title: "Microphone & speech") {
            Text("Oko needs the microphone to hear you. Speech is transcribed on this iPhone.")
                .multilineTextAlignment(.center)
            if permissions.status(.microphone) == .denied {
                Button("Open Settings") { PermissionCenter.openSettings() }
            }
        } footer: {
            Button {
                Task {
                    if granted {
                        onNext()
                    } else {
                        await permissions.request(.microphone)
                        await permissions.request(.speech)
                        if permissions.status(.microphone) == .granted { onNext() }
                    }
                }
            } label: {
                Text(granted ? "Continue" : "Allow").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.onTint)
            .controlSize(.large)
        }
        .task { await permissions.refresh() }
    }
}

private struct OptionalAccessStep: View {
    let permissions: PermissionCenter
    let onNext: () -> Void

    private let kinds: [PermissionCenter.Kind] = [.alarms, .calendars, .reminders, .contacts, .location, .music]

    var body: some View {
        OnboardingPage(systemImage: "lock.open.fill", title: "Optional access") {
            Text("Allow what you want Oko to help with. Oko also asks when it first needs something.")
                .multilineTextAlignment(.center)
            VStack(spacing: 0) {
                ForEach(kinds) { kind in
                    PermissionRow(kind: kind, permissions: permissions)
                        .padding(.vertical, 8)
                    Divider()
                }
            }
        } footer: {
            Button(action: onNext) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.onTint)
            .controlSize(.large)
        }
        .task { await permissions.refresh() }
    }
}

/// One permission with its status and Allow / Open Settings.
struct PermissionRow: View {
    let kind: PermissionCenter.Kind
    let permissions: PermissionCenter

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: kind.systemImage)
                .foregroundStyle(.tint)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                Text(kind.reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            switch permissions.status(kind) {
            case .notDetermined:
                Button("Allow") { Task { await permissions.request(kind) } }
                    .buttonStyle(.bordered)
            case .granted:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Allowed")
            case .limited, .denied:
                Button("Open Settings") { PermissionCenter.openSettings() }
                    .buttonStyle(.bordered)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct QuickAccessStep: View {
    let onFinish: () -> Void

    var body: some View {
        OnboardingPage(systemImage: "button.horizontal.top.press.fill", title: "Quick access") {
            ActivationHelpContent()
        } footer: {
            Button(action: onFinish) {
                Text("Start using Oko").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.onTint)
            .controlSize(.large)
            .accessibilityIdentifier("finishOnboarding")
        }
    }
}

/// Action Button, Control, and Siri instructions.
struct ActivationHelpContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Action Button").font(.headline)
                    Text("Settings → Action Button → Shortcut → “Talk to Oko”.")
                }
            } icon: {
                Image(systemName: "button.horizontal.top.press")
            }
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Control Center & Lock Screen").font(.headline)
                    Text("Add the “Talk to Oko” control.")
                }
            } icon: {
                Image(systemName: "switch.2")
            }
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Siri").font(.headline)
                    Text("Say “Hey Siri, Oko”. Siri must be on and set to a language Siri supports, such as English, because Siri does not support Polish.")
                }
            } icon: {
                Image(systemName: "mic.circle")
            }
            Text("From the Lock Screen, iPhone asks you to unlock before Oko opens.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
