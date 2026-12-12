import SwiftUI

/// The small circular button next to the mic that switches to typing.
struct KeyboardButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "keyboard")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Type a message")
        .accessibilityIdentifier("keyboardButton")
    }
}

/// Text field shown instead of the mic while typing. It takes focus when it appears, so the
/// keyboard pops up; losing focus with nothing typed cancels.
struct TypedPromptBar: View {
    let onSubmit: (String) -> Void
    let onSwitchToVoice: () -> Void
    let onCancel: () -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button(action: onSwitchToVoice) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .accessibilityLabel("Start listening")
            .accessibilityIdentifier("switchToVoice")

            TextField("Type a message", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .focused($focused)
                .submitLabel(.send)
                .onSubmit(send)
                .padding(.vertical, 8)
                .accessibilityIdentifier("promptField")

            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
                    .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .disabled(!canSend)
            .opacity(canSend ? 1 : 0.4)
            .accessibilityLabel("Send")
            .accessibilityIdentifier("sendPrompt")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 16)
        .onAppear { focused = true }
        .onChange(of: focused) { _, isFocused in
            if !isFocused, !canSend { onCancel() }
        }
    }

    private func send() {
        guard canSend else { return }
        let prompt = text
        text = ""
        onSubmit(prompt)
    }
}
