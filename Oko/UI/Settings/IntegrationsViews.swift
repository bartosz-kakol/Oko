import OkoKit
import SwiftUI

/// Settings → Integrations: the bundled integrations, each off until the user turns it on.
struct IntegrationsListView: View {
    let settings: SettingsStore
    @Environment(\.scenePhase) private var scenePhase
    /// Bumped when Oko returns to the foreground: the user may have installed or removed an app.
    @State private var recheck = 0

    var body: some View {
        let _ = recheck
        List {
            Section {
                ForEach(Integration.all) { integration in
                    NavigationLink { IntegrationDetailView(settings: settings, integration: integration) } label: {
                        LabeledContent {
                            Text(IntegrationStatus(integration, settings: settings).label)
                        } label: {
                            Label(integration.title, systemImage: integration.systemImage)
                        }
                    }
                }
            } footer: {
                Text("Integrations are sets of tools for other apps, built into Oko. Each one stays off until you turn it on.")
            }
        }
        .navigationTitle("Integrations")
        .onChange(of: scenePhase) { if scenePhase == .active { recheck += 1 } }
    }
}

/// Whether an integration is in use, for the list and the detail page.
enum IntegrationStatus {
    case off
    case on
    /// On, but a requirement isn't met, so Oko doesn't use it.
    case waiting

    @MainActor
    init(_ integration: Integration, settings: SettingsStore) {
        if !settings.enabledIntegrations.contains(integration.id) {
            self = .off
        } else {
            self = integration.unmetRequirements.isEmpty ? .on : .waiting
        }
    }

    var label: String {
        switch self {
        case .off: String(localized: "Off")
        case .on: String(localized: "On")
        case .waiting: String(localized: "Not available")
        }
    }
}

struct IntegrationDetailView: View {
    let settings: SettingsStore
    let integration: Integration
    @Environment(\.scenePhase) private var scenePhase
    @State private var recheck = 0

    private var isEnabled: Binding<Bool> {
        Binding {
            settings.enabledIntegrations.contains(integration.id)
        } set: { on in
            if on { settings.enabledIntegrations.insert(integration.id) } else { settings.enabledIntegrations.remove(integration.id) }
        }
    }

    var body: some View {
        let _ = recheck
        let status = IntegrationStatus(integration, settings: settings)
        Form {
            Section {
                Toggle(isOn: isEnabled) {
                    Label(integration.title, systemImage: integration.systemImage)
                }
            } footer: {
                Text(integration.summary)
            }

            if !integration.requirements.isEmpty {
                Section {
                    ForEach(integration.requirements, id: \.self) { requirement in
                        RequirementRow(requirement: requirement)
                    }
                } header: {
                    Text("Requirements")
                } footer: {
                    if status == .waiting {
                        Text("Oko won't use \(integration.title) until every requirement is met.")
                    }
                }
            }

            Section {
                ForEach(integration.tools) { tool in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.title)
                            Text(tool.summary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: tool.systemImage)
                    }
                }
            } header: {
                Text("What Oko can do")
            }
        }
        .navigationTitle(integration.title)
        .onChange(of: scenePhase) { if scenePhase == .active { recheck += 1 } }
        .sensoryFeedback(.selection, trigger: isEnabled.wrappedValue)
    }
}

private struct RequirementRow: View {
    let requirement: IntegrationRequirement

    var body: some View {
        let met = requirement.isMet
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(requirement.title)
                if !met {
                    Text(requirement.unmetHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: met ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(met ? .green : .orange)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(met ? Text("Met") : Text("Not met"))
    }
}

/// Settings → Music app: the app Oko uses when a request doesn't name one.
struct MusicProviderView: View {
    let settings: SettingsStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var recheck = 0

    var body: some View {
        let _ = recheck
        let snapshot = IntegrationSnapshot.current(settings)
        Form {
            Section {
                ForEach(MusicProvider.allCases) { provider in
                    MusicProviderRow(
                        provider: provider,
                        selected: snapshot.musicProvider == provider,
                        unavailableReason: unavailableReason(provider, active: snapshot.active)
                    ) {
                        settings.defaultMusicProvider = provider
                    }
                }
            } footer: {
                Text("Oko uses this app when you ask for music without naming one. You can always name the app, for example “Play Kult on Spotify”.")
            }
        }
        .navigationTitle("Music app")
        .onChange(of: scenePhase) { if scenePhase == .active { recheck += 1 } }
    }

    private func unavailableReason(_ provider: MusicProvider, active: Set<IntegrationID>) -> String? {
        guard let id = provider.integration, !active.contains(id) else { return nil }
        let integration = Integration.with(id)
        if !settings.enabledIntegrations.contains(id) {
            return String(localized: "Turn on the \(integration.title) integration first.")
        }
        return integration.unmetRequirements.first?.unmetHint
    }
}

private struct MusicProviderRow: View {
    let provider: MusicProvider
    let selected: Bool
    let unavailableReason: String?
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: provider.name)
                        .foregroundStyle(unavailableReason == nil ? .primary : .secondary)
                    if let unavailableReason {
                        Text(unavailableReason)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(unavailableReason != nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: selected) { _, now in now }
    }
}
