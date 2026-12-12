import ActivityKit
import AppIntents
import OkoKit
import SwiftUI
import WidgetKit

/// Coarse session states while Oko is in the background.
/// Widgets can't run looping animations, so the gradients move only when the phase changes.
struct OkoSessionLiveActivity: Widget {
    typealias State = OkoSessionAttributes.ContentState

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OkoSessionAttributes.self) { context in
            LockScreenView(state: context.state, theme: context.attributes.accentTheme)
                .padding()
                .background { LockScreenGlow(theme: context.attributes.accentTheme, phase: context.state.phase) }
                .activityBackgroundTint(.clear)
        } dynamicIsland: { context in
            let theme = context.attributes.accentTheme
            let phase = context.state.phase
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    GradientSymbol(systemName: "eye.fill", palette: theme.palette, phase: phase)
                        .font(.title2)
                        .background {
                            Circle()
                                .fill(RadialGradient(colors: [theme.glow.opacity(0.45), .clear], center: .center, startRadius: 0, endRadius: 22))
                                .frame(width: 44, height: 44)
                        }
                        // Keeps the eye clear of the island's rounded corner. No top padding: the
                        // glow's region starts right under this row, so a shorter row raises it.
                        .padding(.leading, 14)
                        .accessibilityLabel("Oko")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: Self.glyph(for: context.state))
                        .font(.title3)
                        .foregroundStyle(theme.glow)
                        .contentTransition(.symbolEffect(.replace))
                        .padding(.trailing, 14)
                }
                // No center region: the title sits in the bottom region, so the glow behind it
                // starts right under the camera row instead of below the title.
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(Self.title(for: context.state))
                            .font(.headline)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                        if let confirmation = context.state.confirmation {
                            Text(confirmation.detail).font(.subheadline).lineLimit(2).privacySensitive()
                            ConfirmationButtons(confirmation: confirmation, theme: theme)
                        } else {
                            HStack {
                                if let result = context.state.result, phase != .result {
                                    Text(result).font(.subheadline).lineLimit(1)
                                }
                                Spacer()
                                ToggleButton(state: context.state, theme: theme)
                            }
                        }
                    }
                    // Room for the glow to fade out; the system clips it to this region.
                    .padding(.horizontal, 8)
                    .padding(.top, 20)
                    .padding(.bottom, 18)
                    .background { IslandGlow(palette: theme.palette, phase: phase) }
                }
            } compactLeading: {
                GradientSymbol(systemName: "eye.fill", palette: theme.palette, phase: phase)
                    .padding(.leading, 2)
            } compactTrailing: {
                Image(systemName: Self.glyph(for: context.state))
                    .foregroundStyle(theme.glow)
                    .contentTransition(.symbolEffect(.replace))
            } minimal: {
                GradientSymbol(systemName: Self.glyph(for: context.state), palette: theme.palette, phase: phase)
            }
            .keylineTint(theme.glow)
        }
    }

    static func glyph(for state: State) -> String {
        switch state.phase {
        case .listening: "waveform"
        case .thinking: "ellipsis"
        case .action: "gearshape"
        case .result:
            switch state.resultKind {
            case .failure: "xmark.circle"
            case .info: "info.circle"
            default: "checkmark.circle"
            }
        }
    }

    static func title(for state: State) -> String {
        switch state.phase {
        case .listening: String(localized: "Listening…")
        case .thinking: String(localized: "Thinking…")
        case .action: state.label ?? String(localized: "Running an action…")
        case .result: state.result ?? String(localized: "Done")
        }
    }
}

private extension OkoSessionAttributes.ContentState.Phase {
    /// How far the gradients have turned in this phase, so each change moves them along.
    var step: Int {
        switch self {
        case .listening: 0
        case .thinking: 1
        case .action: 2
        case .result: 3
        }
    }
}

/// Phase changes in a Live Activity may animate for up to 2 s.
private let phaseAnimation = Animation.smooth(duration: 1.2)

private struct LockScreenView: View {
    let state: OkoSessionLiveActivity.State
    let theme: AccentTheme

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let confirmation = state.confirmation {
                ConfirmationButtons(confirmation: confirmation, theme: theme)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Group {
                // The pastels fade into a white background, so light mode uses the deeper tint.
                if colorScheme == .dark {
                    GradientSymbol(systemName: "eye.fill", palette: theme.palette, phase: state.phase)
                } else {
                    Image(systemName: "eye.fill").foregroundStyle(theme.tint)
                }
            }
            .font(.title2)
            .accessibilityLabel("Oko")
            VStack(alignment: .leading, spacing: 2) {
                Text(OkoSessionLiveActivity.title(for: state))
                    .font(.headline)
                    .lineLimit(2)
                    .contentTransition(.opacity)
                if let confirmation = state.confirmation {
                    Text(confirmation.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).privacySensitive()
                } else if state.phase == .action, let label = state.label {
                    Text(label).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if state.confirmation == nil {
                // Hidden rather than removed in the result phase: iOS keeps the activity's height,
                // and a shorter view would leave bands of system material above and below the glow.
                let showsButton = state.phase != .result
                ToggleButton(state: state, theme: theme)
                    .opacity(showsButton ? 1 : 0)
                    .disabled(!showsButton)
                    .accessibilityHidden(!showsButton)
            }
        }
    }
}

/// A still version of the app's ambient glow; the blobs drift to a new spot on each phase change.
private struct LockScreenGlow: View {
    let theme: AccentTheme
    let phase: OkoSessionAttributes.ContentState.Phase

    @Environment(\.colorScheme) private var colorScheme

    /// Blob centers per phase, in unit coordinates. The first one sits behind the eye.
    private static let layouts: [[UnitPoint]] = [
        [UnitPoint(x: 0.08, y: 0.5), UnitPoint(x: 0.45, y: 1.1), UnitPoint(x: 0.95, y: 0.8), UnitPoint(x: 0.75, y: -0.1)],
        [UnitPoint(x: 0.1, y: 0.35), UnitPoint(x: 0.7, y: 1.05), UnitPoint(x: 0.9, y: 0.2), UnitPoint(x: 0.35, y: -0.15)],
        [UnitPoint(x: 0.12, y: 0.6), UnitPoint(x: 0.95, y: 0.95), UnitPoint(x: 0.6, y: -0.1), UnitPoint(x: 0.3, y: 1.1)],
        [UnitPoint(x: 0.08, y: 0.45), UnitPoint(x: 0.3, y: -0.1), UnitPoint(x: 0.6, y: 1.1), UnitPoint(x: 1.0, y: 0.45)],
    ]
    private static let radii: [CGFloat] = [0.32, 0.36, 0.3, 0.24]
    private static let opacities: [Double] = [1, 0.7, 0.6, 0.5]

    var body: some View {
        let palette = theme.palette
        let strength = colorScheme == .dark ? 0.4 : 0.45
        let layout = Self.layouts[phase.step]
        GeometryReader { proxy in
            let size = proxy.size
            let span = max(size.width, size.height)
            ZStack {
                ForEach(0..<4, id: \.self) { index in
                    let radius = span * Self.radii[index]
                    Circle()
                        .fill(RadialGradient(
                            colors: [palette[index].opacity(strength * Self.opacities[index]), palette[index].opacity(0)],
                            center: .center, startRadius: 0, endRadius: radius
                        ))
                        .frame(width: radius * 2, height: radius * 2)
                        .position(x: layout[index].x * size.width, y: layout[index].y * size.height)
                }
            }
            .animation(phaseAnimation, value: phase)
        }
        .background(Color(uiColor: .systemBackground))
        .accessibilityHidden(true)
    }
}

/// An SF Symbol filled with the palette; the gradient turns a quarter on each phase change.
private struct GradientSymbol: View {
    let systemName: String
    let palette: [Color]
    let phase: OkoSessionAttributes.ContentState.Phase

    var body: some View {
        Image(systemName: systemName)
            .hidden()
            .overlay {
                LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .scaleEffect(1.5)
                    .rotationEffect(.degrees(Double(phase.step) * 90))
                    .animation(phaseAnimation, value: phase)
                    .mask { Image(systemName: systemName).contentTransition(.symbolEffect(.replace)) }
            }
    }
}

/// Soft light in the palette behind the expanded island's lower half, like the app's ambient glow.
/// Separate pools of light that only touch at their edges, tied together by a faint wash. They reach
/// just past the region, and a thin mask finishes the last few points, so the top row stays pure black
/// (blending with the camera hardware) and the system's clip of the region never shows. The pools
/// drift on each phase change.
private struct IslandGlow: View {
    let palette: [Color]
    let phase: OkoSessionAttributes.ContentState.Phase

    /// One pool of light: its full width and height as fractions of the region's, its tilt in degrees,
    /// and how much of which palette color it holds.
    private struct Blob {
        let width, height, angle: Double
        let color: Int
        let light: Double

        init(_ width: Double, _ height: Double, _ angle: Double, _ color: Int, _ light: Double) {
            self.width = width
            self.height = height
            self.angle = angle
            self.color = color
            self.light = light
        }
    }

    /// The first entry is the wash that keeps the pools reading as one glow rather than separate spots.
    private static let blobs: [Blob] = [
        Blob(1.05, 1.1, 0, 3, 0.1),
        Blob(0.6, 1.2, -6, 0, 0.56),
        Blob(0.48, 0.95, 7, 1, 0.5),
        Blob(0.36, 0.66, -8, 3, 0.4),
        Blob(0.25, 0.62, 0, 2, 0.24),
    ]
    /// Blob centers per phase, in unit coordinates and in the order of `blobs`. Random, but kept where the
    /// two largest pools stay apart and every pool touches another, and the largest changes sides each time.
    private static let layouts: [[UnitPoint]] = [
        [.center, UnitPoint(x: 0.28, y: 0.48), UnitPoint(x: 0.75, y: 0.58), UnitPoint(x: 0.54, y: 0.26), UnitPoint(x: 0.48, y: 0.73)],
        [.center, UnitPoint(x: 0.72, y: 0.48), UnitPoint(x: 0.21, y: 0.5), UnitPoint(x: 0.44, y: 0.69), UnitPoint(x: 0.46, y: 0.28)],
        [.center, UnitPoint(x: 0.27, y: 0.47), UnitPoint(x: 0.74, y: 0.34), UnitPoint(x: 0.56, y: 0.74), UnitPoint(x: 0.91, y: 0.59)],
        [.center, UnitPoint(x: 0.7, y: 0.47), UnitPoint(x: 0.24, y: 0.62), UnitPoint(x: 0.46, y: 0.27), UnitPoint(x: 0.1, y: 0.3)],
    ]
    /// Corner radius at the region's edge, concentric with the expanded island's corners.
    private static let cornerRadius: CGFloat = 34

    var body: some View {
        let layout = Self.layouts[phase.step]
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                ForEach(Self.blobs.indices, id: \.self) { index in
                    let blob = Self.blobs[index]
                    let color = palette[blob.color]
                    Ellipse()
                        .fill(EllipticalGradient(
                            stops: [
                                .init(color: color.opacity(blob.light), location: 0),
                                .init(color: color.opacity(blob.light * 0.9), location: 0.25),
                                .init(color: color.opacity(blob.light * 0.62), location: 0.5),
                                .init(color: color.opacity(blob.light * 0.28), location: 0.72),
                                .init(color: color.opacity(blob.light * 0.08), location: 0.88),
                                .init(color: color.opacity(0), location: 1),
                            ],
                            center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5
                        ))
                        .frame(width: size.width * blob.width, height: size.height * blob.height)
                        .rotationEffect(.degrees(blob.angle))
                        .position(x: layout[index].x * size.width, y: layout[index].y * size.height)
                        // Light adds up where blobs overlap, as it does on the black island.
                        .blendMode(.plusLighter)
                }
            }
            .animation(phaseAnimation, value: phase)
            .compositingGroup()
            .mask {
                ZStack {
                    RoundedRectangle(cornerRadius: Self.cornerRadius - 3, style: .continuous)
                        .padding(3)
                        .blur(radius: 2)
                        .opacity(0.5)
                    RoundedRectangle(cornerRadius: Self.cornerRadius - 8, style: .continuous)
                        .padding(8)
                        .blur(radius: 4)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Answers a pending confirmation without opening Oko.
private struct ConfirmationButtons: View {
    let confirmation: OkoSessionLiveActivity.State.Confirmation
    let theme: AccentTheme

    var body: some View {
        HStack {
            Button(intent: ResolveConfirmationIntent(confirmationId: confirmation.id, approved: false)) {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            Button(intent: ResolveConfirmationIntent(confirmationId: confirmation.id, approved: true)) {
                Text(confirmation.confirmTitle)
                    .foregroundStyle(confirmation.destructive ? Color.white : Color(uiColor: .systemBackground))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(confirmation.destructive ? .red : theme.tint)
        }
    }
}

/// "Stop" while listening, "End" otherwise.
private struct ToggleButton: View {
    let state: OkoSessionLiveActivity.State
    let theme: AccentTheme

    var body: some View {
        let isListening = state.phase == .listening
        Button(intent: ToggleSessionIntent()) {
            Text(isListening ? "Stop" : "End")
                // Black on the pastel (Dynamic Island, dark mode), white on the deeper shade.
                .foregroundStyle(isListening ? Color.white : Color(uiColor: .systemBackground))
        }
        .buttonStyle(.borderedProminent)
        .tint(isListening ? .red : theme.tint)
    }
}
