import SwiftUI

/// "What's New in Oko": the features of an update, shown once after it, in the style of the
/// welcome sheets of Apple's own apps.
struct WhatsNewView: View {
    let notes: ReleaseNotes
    let onContinue: () -> Void

    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 44) {
                    header
                    VStack(alignment: .leading, spacing: 30) {
                        ForEach(Array(notes.features.enumerated()), id: \.element.id) { index, feature in
                            FeatureRow(feature: feature)
                                .opacity(appeared ? 1 : 0)
                                .offset(y: appeared || reduceMotion ? 0 : 12)
                                .animation(.smooth(duration: 0.5).delay(0.15 + 0.1 * Double(index)), value: appeared)
                        }
                    }
                }
                .padding(.horizontal, 32)
                .padding(.top, 56)
                .padding(.bottom, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)

            Button(action: onContinue) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.onTint)
            .controlSize(.large)
            .frame(maxWidth: 560)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
            .accessibilityIdentifier("whatsNewContinue")
        }
        .onAppear { appeared = true }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Text("What’s New in \(Text(verbatim: "Oko").foregroundStyle(.tint))")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text("Version \(notes.version)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}

private struct FeatureRow: View {
    let feature: ReleaseNotes.Feature

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            Image(systemName: feature.systemImage)
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(.tint)
                .frame(width: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(feature.title)
                    .font(.headline)
                Text(feature.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    WhatsNewView(notes: .v1_2) {}
}
