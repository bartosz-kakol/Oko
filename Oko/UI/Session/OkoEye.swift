import OkoKit
import SwiftUI

/// Oko's eye. Blinks now and then, breathes (faster while Oko works), and brightens with the microphone `level`.
/// All motion is transform, opacity or brightness changes, so nothing is redrawn per frame.
struct OkoEye: View {
    let size: CGFloat
    /// 0…1, the microphone level while listening.
    var level: Double = 0
    var isBusy = false

    @State private var blinking = false
    @Environment(\.accentTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            halo
                .phaseAnimator(reduceMotion ? [true] : [false, true]) { content, phase in
                    content
                        .scaleEffect(phase ? 1 : 0.85)
                        .opacity(phase ? (isBusy ? 0.85 : 0.5) : 0.3)
                } animation: { _ in
                    .easeInOut(duration: isBusy ? 0.9 : 2.6)
                }
            halo
                .scaleEffect(0.9 + level * 0.4)
                .opacity(level)
            Circle()
                .fill(.tint.opacity(0.16))
                .overlay(Circle().strokeBorder(.tint.opacity(0.4), lineWidth: max(1, size / 60)))
                .frame(width: size, height: size)
            Image(systemName: "eye.fill")
                .font(.system(size: size * 0.48, weight: .medium))
                .foregroundStyle(.tint)
                .scaleEffect(x: 1, y: blinking ? 0.1 : 1)
        }
        .brightness(level * (colorScheme == .dark ? 0.25 : 0.12))
        .animation(.linear(duration: 0.1), value: level)
        .frame(width: size, height: size)
        .task(id: reduceMotion) { await blinkLoop() }
        .accessibilityHidden(true)
    }

    private var halo: some View {
        Circle()
            .fill(RadialGradient(colors: [theme.glow.opacity(0.9), theme.glow.opacity(0)], center: .center, startRadius: size * 0.25, endRadius: size))
            .frame(width: size * 2, height: size * 2)
    }

    /// A quick blink every few seconds.
    private func blinkLoop() async {
        guard !reduceMotion else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(Double.random(in: 3.5...6.5)))
            withAnimation(.easeIn(duration: 0.08)) { blinking = true }
            try? await Task.sleep(for: .milliseconds(110))
            withAnimation(.easeOut(duration: 0.12)) { blinking = false }
        }
    }
}
