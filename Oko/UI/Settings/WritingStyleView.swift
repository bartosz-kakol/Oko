import OkoKit
import SwiftUI

/// Up to four samples of how the user writes. Oko writes the messages it composes in that style,
/// and the input of shortcuts whose "Write in my style" option is on.
struct WritingStyleView: View {
    let settings: SettingsStore
    @State private var samples: [String]

    init(settings: SettingsStore) {
        self.settings = settings
        let stored = Array(settings.writingSamples.prefix(WritingStyle.maxSamples))
        _samples = State(initialValue: stored + Array(repeating: "", count: WritingStyle.maxSamples - stored.count))
    }

    var body: some View {
        Form {
            Section {
                ForEach(samples.indices, id: \.self) { index in
                    SampleField(index: index + 1, text: $samples[index])
                }
            } footer: {
                Text("Write up to 4 messages the way you usually text, for example to friends or at work. When Oko writes a message for you, it copies their tone, punctuation, and emoji, not their content. They're sent to Oko's server with each request.")
            }
        }
        .navigationTitle("Writing style")
        .onChange(of: samples) {
            // Kept as typed (blank slots too); sessions use `effectiveWritingSamples`.
            settings.writingSamples = samples
        }
    }
}

private struct SampleField: View {
    let index: Int
    @Binding var text: String

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            TextField("Sample \(index)", text: $text, axis: .vertical)
                .lineLimit(1...6)
                // A sample must stay exactly as typed: autocorrect would change the style.
                .autocorrectionDisabled()
                .frame(maxWidth: .infinity, alignment: .leading)
                .onChange(of: text) {
                    if text.count > WritingStyle.maxSampleLength {
                        text = String(text.prefix(WritingStyle.maxSampleLength))
                    }
                }
            if !text.isEmpty {
                Text(verbatim: "\(text.count)/\(WritingStyle.maxSampleLength)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        // Otherwise the separator starts at the trailing counter.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}
