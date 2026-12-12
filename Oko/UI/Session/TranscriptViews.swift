import OkoKit
import SwiftUI

/// Final transcript (or the dimmed live volatile text while listening).
struct UserBubble: View {
    let text: String
    let isLive: Bool

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            Text(text)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .foregroundStyle(isLive ? AnyShapeStyle(.secondary) : AnyShapeStyle(.onTint))
                .background(isLive ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.tint), in: .rect(cornerRadius: 18))
                .accessibilityLabel(isLive ? Text("Listening: \(text)") : Text(text))
                .accessibilityIdentifier(isLive ? "liveTranscript" : "userBubble")
        }
    }
}

/// Streamed assistant text with a typing caret.
struct AssistantText: View {
    let text: String
    let streaming: Bool

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 2) {
            Text(text)
                .textSelection(.enabled)
            if streaming {
                Text("▍")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 32)
        }
        .padding(.horizontal, 4)
        .accessibilityIdentifier("assistantText")
    }
}

struct StatusLine: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ThinkingIndicator: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.title2)
            .foregroundStyle(.secondary)
            .symbolEffect(.variableColor.iterative, options: .repeating)
            .padding(.horizontal, 4)
            .accessibilityLabel("Thinking")
    }
}

/// The model's thinking: a small label that pulses while live and expands to the summary on tap.
struct ThinkingRow: View {
    let text: String
    let streaming: Bool
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("Thinking…")
                    if !text.isEmpty {
                        Image(systemName: "chevron.right")
                            .imageScale(.small)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .phaseAnimator(streaming ? [1, 0.45] : [1]) { label, opacity in
                    label.opacity(opacity)
                } animation: { _ in
                    .easeInOut(duration: 0.8)
                }
                .padding(.vertical, 6)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(text.isEmpty)
            .accessibilityHint(isExpanded ? Text("Hide thought process") : Text("Show thought process"))
            .accessibilityIdentifier("thinkingRow")
            if isExpanded {
                Text(text)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("thinkingText")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

/// A local confirmation with an optional 6-second Undo.
struct ActionCardView: View {
    let card: ActionCard
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: card.state == .normal ? card.icon.rawValue : (card.state == .undone ? "arrow.uturn.backward.circle" : CardIcon.cancelled.rawValue))
                .font(.title3)
                .foregroundStyle(card.state == .normal ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 28)
                .accessibilityHidden(true)
            Text(card.text)
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("actionCardText")
            if let deadline = card.undoDeadline, card.undo != nil {
                UndoButton(deadline: deadline, action: onUndo)
            }
        }
        .padding(14)
        .background(.fill.quaternary, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
    }
}

/// Undo with a shrinking ring; disappears when the window ends.
private struct UndoButton: View {
    let deadline: Date
    let action: () -> Void

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1)) { context in
            let remaining = deadline.timeIntervalSince(context.date)
            if remaining > 0 {
                Button(action: action) {
                    HStack(spacing: 6) {
                        Text("Undo")
                        Circle()
                            .trim(from: 0, to: remaining / SessionController.undoWindow)
                            .stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("undo")
            }
        }
    }
}

/// A confirm-before-acting card.
struct ConfirmationCardView: View {
    let request: ConfirmationRequest
    let resolved: Bool?
    let onResolve: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(request.title, systemImage: request.icon.rawValue)
                .font(.headline)
            ForEach(Array(request.lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let resolved {
                Text(resolved ? request.confirmTitle : String(localized: "Cancelled"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Button("Cancel", role: .cancel) { onResolve(false) }
                        .buttonStyle(.bordered)
                    Spacer()
                    Button(request.confirmTitle, role: request.destructive ? .destructive : nil) { onResolve(true) }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(request.destructive ? .white : .onTint)
                        .accessibilityIdentifier("confirm")
                }
            }
        }
        .padding(14)
        .background(.fill.quaternary, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.tint.opacity(resolved == nil ? 0.5 : 0), lineWidth: 1))
    }
}

struct ErrorCardView: View {
    let card: ErrorCard

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(card.message)
                .frame(maxWidth: .infinity, alignment: .leading)
            if card.action == .openSettings {
                Button("Open Settings") { PermissionCenter.openSettings() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

/// "Shared with Oko's AI" chips under the turn they belong to.
struct SharedChipRow: View {
    let disclosures: [Disclosure]
    let onTap: (Disclosure) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(disclosures) { disclosure in
                    Button {
                        onTap(disclosure)
                    } label: {
                        Label(disclosure.summary, systemImage: "arrow.up.forward.circle")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.fill.tertiary, in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows what was shared")
                }
            }
        }
    }
}

/// The exact `tool_result` content that was sent.
struct SharedDetailSheet: View {
    let disclosure: Disclosure
    @Environment(\.dismiss) private var dismiss

    private var prettyJSON: String {
        (try? JSONValue.parse(disclosure.payloadJSON))?.jsonString(prettyPrinted: true) ?? disclosure.payloadJSON
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(disclosure.summary)
                        .font(.headline)
                    Text(prettyJSON)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(.fill.quaternary, in: .rect(cornerRadius: 12))
                    Text("Sent to Claude (Anthropic) through Oko's server for this request only. Not stored by Oko.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle("Shared with Oko's AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
