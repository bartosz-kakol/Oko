import OkoKit
import SwiftUI

/// The large mic button. Its look follows the session state. `isWide` (while CarPlay is
/// connected) makes it a full-width, taller pill that is easier to hit while driving.
struct MicButton: View {
    let state: SessionState
    var isWide = false
    let action: () -> Void

    @Environment(\.accentTheme) private var theme

    var body: some View {
        Button(action: action) {
            ZStack {
                shape
                    .fill(state.isListening ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint))
                    .frame(width: isWide ? nil : 84, height: isWide ? 132 : 84)
                    .frame(maxWidth: isWide ? .infinity : nil)
                    .shadow(color: state.isListening ? .red.opacity(0.35) : theme.glow.opacity(0.6), radius: 16)
                if state.isListening {
                    ListeningRing(shape: shape, isWide: isWide)
                }
                Image(systemName: symbol)
                    .font(.system(size: isWide ? 48 : 32, weight: .semibold))
                    .foregroundStyle(state.isListening ? AnyShapeStyle(.white) : AnyShapeStyle(.onTint))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: state == .responding)
            }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.6 : 1)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("micButton")
        .sensoryFeedback(.impact, trigger: state.isListening)
    }

    private var shape: AnyShape {
        isWide ? AnyShape(RoundedRectangle(cornerRadius: 36, style: .continuous)) : AnyShape(Circle())
    }

    private var isDisabled: Bool {
        switch state {
        case .preparing, .typing, .finalizing, .awaitingConfirmation, .awaitingSheet: true
        default: false
        }
    }

    private var symbol: String {
        switch state {
        case .listening: "stop.fill"
        case .thinking, .finalizing: "ellipsis"
        case .responding: "waveform"
        case .runningTool: "gearshape.fill"
        default: "mic.fill"
        }
    }

    private var accessibilityLabel: LocalizedStringKey {
        switch state {
        case .listening: "Stop listening"
        case .thinking, .responding, .runningTool: "Interrupt"
        default: "Start listening"
        }
    }
}

/// Animated level ring while listening.
private struct ListeningRing: View {
    let shape: AnyShape
    let isWide: Bool
    @State private var pulse = false

    var body: some View {
        shape
            .stroke(Color.red.opacity(0.35), lineWidth: 6)
            .frame(width: isWide ? nil : 84, height: isWide ? 132 : 84)
            .frame(maxWidth: isWide ? .infinity : nil)
            // The wide pill grows less sideways, so the ring stays on screen.
            .scaleEffect(x: pulse ? (isWide ? 1.06 : 1.35) : 1.0, y: pulse ? (isWide ? 1.25 : 1.35) : 1.0)
            .opacity(pulse ? 0 : 1)
            .onAppear {
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulse = true }
            }
            .accessibilityHidden(true)
    }
}
