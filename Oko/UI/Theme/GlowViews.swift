import OkoKit
import SwiftUI

/// Soft light in the accent colors over the plain black or white background.
/// The main light sits at `focus` (behind the eye) and swells with `level`.
/// Everything that moves is a transform or opacity change, so the gradients are drawn once.
struct AmbientGlow: View {
    let focus: UnitPoint
    /// 0…1, the microphone level while listening.
    let level: Double
    let isActive: Bool

    @State private var drifting = false
    @Environment(\.accentTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = theme.palette
        let strength = colorScheme == .dark ? 0.32 : 0.42
        GeometryReader { proxy in
            let size = proxy.size
            let span = max(size.width, size.height)
            ZStack {
                blob(palette[0], radius: span * 0.42, opacity: strength)
                    .scaleEffect(1 + level * 0.35)
                    .opacity(0.85 + level * 0.6)
                    .animation(.linear(duration: 0.1), value: level)
                    .position(x: focus.x * size.width, y: focus.y * size.height)
                    .offset(x: drifting ? 18 : -18, y: drifting ? -14 : 14)
                    .animation(.easeInOut(duration: 9).repeatForever(), value: drifting)
                blob(palette[1], radius: span * 0.38, opacity: strength * 0.7)
                    .position(x: size.width * 0.1, y: size.height * 0.95)
                    .offset(x: drifting ? 40 : -40, y: drifting ? 30 : -30)
                    .animation(.easeInOut(duration: 13).repeatForever(), value: drifting)
                blob(palette[2], radius: span * 0.32, opacity: strength * 0.6)
                    .position(x: size.width * 0.95, y: size.height * 0.72)
                    .offset(x: drifting ? -36 : 36, y: drifting ? 44 : -44)
                    .animation(.easeInOut(duration: 11).repeatForever(), value: drifting)
                blob(palette[3], radius: span * 0.22, opacity: strength * 0.5)
                    .position(x: size.width * 0.9, y: size.height * 0.12)
                    .offset(x: drifting ? -30 : 30, y: drifting ? 24 : -24)
                    .animation(.easeInOut(duration: 7).repeatForever(), value: drifting)
            }
            .opacity(isActive ? 1 : 0.8)
        }
        .background(Color(uiColor: .systemBackground))
        .animation(.easeInOut(duration: 0.8), value: isActive)
        .onAppear { if !reduceMotion { drifting = true } }
        .accessibilityHidden(true)
    }

    private func blob(_ color: Color, radius: CGFloat, opacity: Double) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color.opacity(opacity), color.opacity(0)], center: .center, startRadius: 0, endRadius: radius))
            .frame(width: radius * 2, height: radius * 2)
    }
}

/// Light that sweeps around the screen edges once each time `trigger` changes, like Siri's.
struct EdgeGlowPulse: View {
    let trigger: Int

    @Environment(\.accentTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Pulse {
        var opacity = 0.0
        /// 0 = the light sits just past the edges, 1 = fully in view.
        var spread = 0.0
        var angle = 0.0
    }

    var body: some View {
        KeyframeAnimator(initialValue: Pulse(), trigger: trigger) { pulse in
            if pulse.opacity > 0.001 {
                EdgeGlow(colors: theme.palette, angle: pulse.angle, spread: pulse.spread)
                    .opacity(pulse.opacity)
            }
        } keyframes: { _ in
            KeyframeTrack(\.opacity) {
                MoveKeyframe(0)
                CubicKeyframe(1, duration: 0.3)
                LinearKeyframe(1, duration: 0.35)
                CubicKeyframe(0, duration: 0.95)
            }
            KeyframeTrack(\.spread) {
                MoveKeyframe(0)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
                CubicKeyframe(0.4, duration: 1.1)
            }
            KeyframeTrack(\.angle) {
                MoveKeyframe(0)
                LinearKeyframe(reduceMotion ? 0 : 320, duration: 1.6)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The edge light: a rotating angular gradient seen through a blurred stroke along the display's corners.
/// Per frame only the gradient's rotation and the mask's scale change; the blur is rasterized once.
private struct EdgeGlow: View {
    let colors: [Color]
    let angle: Double
    let spread: Double

    var body: some View {
        GeometryReader { proxy in
            let side = hypot(proxy.size.width, proxy.size.height)
            AngularGradient(colors: colors + [colors[0]], center: .center)
                .frame(width: side, height: side)
                .rotationEffect(.degrees(angle))
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .mask {
            EdgeMask()
                .scaleEffect(1 + 0.12 * (1 - spread))
        }
    }
}

private struct EdgeMask: View {
    var body: some View {
        let shape = ConcentricRectangle()
        ZStack {
            shape.stroke(lineWidth: 60).blur(radius: 36).opacity(0.8)
            shape.stroke(lineWidth: 22).blur(radius: 12)
            shape.stroke(lineWidth: 6).blur(radius: 2)
        }
        .drawingGroup()
    }
}
