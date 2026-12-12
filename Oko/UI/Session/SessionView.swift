import OkoKit
import SwiftUI

/// The main screen.
struct SessionView: View {
    let model: AppModel

    @State private var showSettings = false
    @State private var showAlarms = false
    @State private var sharedDetail: Disclosure?
    @State private var activationPulse = 0
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    private var session: SessionController { model.session }
    private var alarmBoard: AlarmBoard { model.deps.alarmBoard }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !isElevated { Spacer(minLength: 0) }
                SessionEye(session: session, isElevated: isElevated)
                if isElevated {
                    TranscriptView(session: session, onShowShared: { sharedDetail = $0 })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    Text("Ask Oko to set a timer, check your calendar, call someone, or play music.")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 40)
                        .padding(.top, 28)
                        .transition(.opacity)
                    Spacer(minLength: 0)
                }

                VStack(spacing: 12) {
                    if case .preparing(let progress) = session.state {
                        VStack(spacing: 6) {
                            ProgressView(value: progress)
                            Text("Downloading the speech model…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 40)
                    }
                    if let hint = session.hint {
                        Text(hint)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                    if session.state == .typing {
                        TypedPromptBar(
                            onSubmit: { session.submitTypedPrompt($0) },
                            onSwitchToVoice: { Task { await session.handleActivation(source: .inApp) } },
                            onCancel: { session.cancelTyping() }
                        )
                        // A fresh field (empty, focused, keyboard up) after every turn.
                        .id(session.transcript.count)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else {
                        MicButton(state: session.state, isWide: isInCar) {
                            Task { await session.handleActivation(source: .inApp) }
                        }
                        .padding(.horizontal, isInCar ? 20 : 0)
                        // Overlaid so the mic stays centered whether or not the keyboard button shows.
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .trailing) {
                            if showsKeyboardButton {
                                KeyboardButton {
                                    Task { await session.startTyping() }
                                }
                                .padding(.trailing, 28)
                                .transition(.scale.combined(with: .opacity))
                            }
                        }
                        Text(hintLine)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.bottom, 24)
                .padding(.top, 8)
                .animation(.default, value: session.hint)
                .animation(.snappy, value: session.state == .typing)
                .animation(.snappy, value: showsKeyboardButton)
                .animation(.snappy, value: isInCar)
            }
            .animation(.spring(duration: 0.7, bounce: 0.2), value: isElevated)
            .background { SessionBackdrop(session: session, isElevated: isElevated) }
            .overlay { EdgeGlowPulse(trigger: activationPulse) }
            .navigationTitle("Oko")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Always in the toolbar, empty while there are no alarms: an item added
                // conditionally does not appear while a session is running.
                ToolbarItem(placement: .topBarLeading) {
                    if !alarmBoard.items.isEmpty {
                        AlarmBadgeButton(count: alarmBoard.items.count) { showAlarms = true }
                    }
                }
                .sharedBackgroundVisibility(alarmBoard.items.isEmpty ? .hidden : .visible)
                ToolbarItem(placement: .topBarTrailing) {
                    if session.isSessionActive {
                        Button {
                            session.endSession(playEarcon: true)
                        } label: {
                            Label("End", systemImage: "xmark")
                        }
                        .accessibilityIdentifier("endSession")
                    } else {
                        Button {
                            showSettings = true
                        } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .accessibilityIdentifier("settings")
                    }
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(deps: model.deps)
        }
        .sheet(isPresented: $showAlarms) {
            AlarmListView(board: alarmBoard)
        }
        .sheet(item: $sharedDetail) { disclosure in
            SharedDetailSheet(disclosure: disclosure)
        }
        .sheet(item: Binding(get: { session.composeRequest }, set: { if $0 == nil, let request = session.composeRequest { session.composeFinished(request, delivery: .cancelled) } })) { request in
            MessageComposeView(request: request) { delivery in
                session.composeFinished(request, delivery: delivery)
            }
            .ignoresSafeArea()
        }
        .onChange(of: session.isSessionActive) { _, active in
            // Starting a session dismisses Settings and the alarm list.
            if active {
                showSettings = false
                showAlarms = false
            }
        }
        .onChange(of: session.state) { old, new in
            // Tools may have set or cancelled alarms; notification alarms send no updates.
            if old.isInTurn, !new.isInTurn { Task { await alarmBoard.refresh() } }
            if (old == .idle || old == .ended), new != .idle, new != .ended { activationPulse += 1 }
            // VoiceOver: announce the reply when the turn completes, not per delta.
            guard voiceOverEnabled, old == .responding, new != .responding,
                  let last = session.transcript.last, case .assistant(let text, _) = last.kind else { return }
            AccessibilityNotification.Announcement(text).post()
        }
    }

    /// The eye moves to the top once a session starts, and stays there while a transcript is shown.
    private var isElevated: Bool {
        (session.state != .idle && session.state != .ended) || !session.transcript.isEmpty
    }

    /// CarPlay is connected: the mic button becomes a wide pill and typing is hidden.
    private var isInCar: Bool { model.deps.carPlay.isActive }

    /// Only while nothing is happening: no session, or waiting for a follow-up before any speech.
    /// Never in the car, where the wide mic button takes the whole row.
    private var showsKeyboardButton: Bool {
        guard !isInCar else { return false }
        return switch session.state {
        case .idle, .ended: true
        case .listening(.followUp): session.volatileText.isEmpty
        default: false
        }
    }

    private var hintLine: LocalizedStringKey {
        switch session.state {
        case .listening: session.volatileText.isEmpty ? "Tap to end" : "Tap when you're done"
        case .thinking, .responding, .runningTool: "Tap to interrupt"
        case .preparing, .starting, .typing, .finalizing, .awaitingConfirmation, .awaitingSheet: " "
        case .idle, .ended: "Tap to talk"
        }
    }
}

/// Scrolling transcript, newest at the bottom, auto-scrolling.
struct TranscriptView: View {
    let session: SessionController
    let onShowShared: (Disclosure) -> Void

    /// The row already says the model is thinking, so the indicator would repeat it.
    private var isThinkingRowLast: Bool {
        if case .thinking = session.transcript.last?.kind { return true }
        return false
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(session.transcript) { item in
                        TranscriptRow(item: item, session: session, onShowShared: onShowShared)
                            .id(item.id)
                    }
                    if session.state.isListening || session.state == .finalizing {
                        UserBubble(text: session.volatileText.isEmpty ? String(localized: "Listening…") : session.volatileText, isLive: true)
                            .id("live")
                    }
                    if let status = session.statusLine {
                        StatusLine(text: status)
                            .id("status")
                    } else if session.state == .thinking, !isThinkingRowLast {
                        ThinkingIndicator()
                            .id("thinking")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.transcript) {
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: session.volatileText) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }
}

/// The eye: centered and large when idle, small at the top during a session.
/// Reads the microphone level here so only the eye redraws at the meter's rate.
private struct SessionEye: View {
    let session: SessionController
    let isElevated: Bool

    var body: some View {
        OkoEye(size: 128, level: session.inputLevel, isBusy: session.state.isInTurn)
            .scaleEffect(isElevated ? 0.45 : 1)
            .frame(height: isElevated ? 64 : 128)
            .padding(.top, isElevated ? 4 : 0)
    }
}

/// The ambient glow behind the session screen, following the eye.
private struct SessionBackdrop: View {
    let session: SessionController
    let isElevated: Bool

    var body: some View {
        AmbientGlow(
            focus: isElevated ? UnitPoint(x: 0.5, y: 0.06) : UnitPoint(x: 0.5, y: 0.4),
            level: session.inputLevel,
            isActive: session.state != .idle && session.state != .ended
        )
        .animation(.spring(duration: 0.9, bounce: 0.15), value: isElevated)
        .ignoresSafeArea()
    }
}

struct TranscriptRow: View {
    let item: TranscriptItem
    let session: SessionController
    let onShowShared: (Disclosure) -> Void

    var body: some View {
        switch item.kind {
        case .user(let text):
            UserBubble(text: text, isLive: false)
        case .assistant(let text, let streaming):
            AssistantText(text: text, streaming: streaming)
        case .thinking(let text, let streaming):
            ThinkingRow(text: text, streaming: streaming)
        case .action(let card):
            ActionCardView(card: card) {
                Task { await session.performUndo(itemId: item.id) }
            }
        case .confirmation(let request, let resolved):
            ConfirmationCardView(request: request, resolved: resolved) { approved in
                session.resolveConfirmation(itemId: item.id, approved: approved)
            }
        case .error(let card):
            ErrorCardView(card: card)
        case .shared(let disclosures):
            SharedChipRow(disclosures: disclosures, onTap: onShowShared)
        }
    }
}
