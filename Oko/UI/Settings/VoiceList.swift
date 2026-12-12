import AVFoundation
import Observation
import SwiftUI

/// Streams voice samples with `AVPlayer` (no saved file). One preview at a time.
@Observable
final class VoicePreviewPlayer {
    private(set) var playingId: String?
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    func toggle(_ voice: VoiceCatalog.Voice, language: AssistantLanguage) {
        if playingId == voice.id {
            stop()
            return
        }
        stop()
        guard let url = voice.sampleURL(for: language) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        self.player = player
        playingId = voice.id
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        player.play()
    }

    func stop() {
        player?.pause()
        player = nil
        playingId = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }
}

/// Every voice in the catalog. Those that can't speak the current assistant language are greyed out.
struct VoiceList: View {
    let deps: AppDependencies
    @State private var preview = VoicePreviewPlayer()
    @State private var isLoading = false

    private var language: AssistantLanguage { deps.settings.assistantLanguage }

    private var unavailableNotice: LocalizedStringKey {
        switch language {
        case .pl: "Not available in Polish"
        case .en: "Not available in English"
        }
    }

    var body: some View {
        Group {
            if let catalog = deps.voiceCatalog {
                let selected = deps.settings.effectiveVoicePreset(for: language, catalog: catalog)
                VStack(spacing: 0) {
                    ForEach(catalog.voices) { voice in
                        row(for: voice, isSelected: voice.id == selected)
                        Divider()
                    }
                }
            } else if isLoading {
                ProgressView()
            } else if deps.voiceCatalogFailed || deps.voiceCatalog == nil {
                HStack {
                    Text("Couldn't load voices")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry") { Task { await reload() } }
                }
            }
        }
        .task { await reload() }
        .onDisappear { preview.stop() }
    }

    @ViewBuilder
    private func row(for voice: VoiceCatalog.Voice, isSelected: Bool) -> some View {
        let isAvailable = voice.supports(language)
        HStack {
            Button {
                deps.settings.voicePresetByLanguage[language.rawValue] = voice.id
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voice.displayName)
                            .foregroundStyle(isAvailable ? .primary : .secondary)
                        if !isAvailable {
                            Text(unavailableNotice)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityLabel("Selected")
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!isAvailable)
            if isAvailable {
                Button {
                    preview.toggle(voice, language: language)
                } label: {
                    Image(systemName: preview.playingId == voice.id ? "stop.circle.fill" : "play.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .disabled(voice.sampleURL(for: language) == nil)
                .accessibilityLabel(preview.playingId == voice.id ? "Stop preview" : "Play preview")
            }
        }
        .padding(.vertical, 10)
    }

    private func reload() async {
        isLoading = true
        await deps.loadVoices()
        isLoading = false
    }
}
