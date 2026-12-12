import EventKit
import OkoKit
import SwiftUI

/// Settings sheet. Opens only while no session is active.
struct SettingsView: View {
    let deps: AppDependencies
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { LanguageView(deps: deps) } label: {
                        LabeledContent {
                            Text(verbatim: deps.settings.assistantLanguage.nativeName)
                        } label: {
                            Label("Language", systemImage: "character.bubble")
                        }
                    }
                    if deps.speechAssets.status != .unknown {
                        SpeechAssetStatusView(assets: deps.speechAssets)
                    }
                }
                Section {
                    NavigationLink { CalendarsRemindersView(deps: deps) } label: {
                        Label("Calendars & Reminders", systemImage: "calendar")
                    }
                    NavigationLink { ShortcutsListView(deps: deps) } label: {
                        LabeledContent {
                            Text("\(deps.mappings.mappings.count)")
                        } label: {
                            Label("Shortcuts", systemImage: "square.stack.3d.up")
                        }
                    }
                    NavigationLink { WritingStyleView(settings: deps.settings) } label: {
                        LabeledContent {
                            Text("\(deps.settings.effectiveWritingSamples.count)")
                        } label: {
                            Label("Writing style", systemImage: "text.quote")
                        }
                    }
                    NavigationLink { IntegrationsListView(settings: deps.settings) } label: {
                        LabeledContent {
                            Text("\(deps.settings.enabledIntegrations.count)")
                        } label: {
                            Label("Integrations", systemImage: "puzzlepiece.extension")
                        }
                    }
                    NavigationLink { MusicProviderView(settings: deps.settings) } label: {
                        LabeledContent {
                            Text(verbatim: IntegrationSnapshot.current(deps.settings).musicProvider.name)
                        } label: {
                            Label("Music app", systemImage: "music.note")
                        }
                    }
                    NavigationLink { MusicDuringSessionView(settings: deps.settings) } label: {
                        LabeledContent {
                            Text(deps.settings.musicDuringSession.shortName)
                        } label: {
                            Label("While Oko listens", systemImage: "music.note.list")
                        }
                    }
                }
                Section {
                    NavigationLink { VoiceView(deps: deps) } label: {
                        Label("Voice", systemImage: "speaker.wave.2")
                    }
                    NavigationLink { AccentColorView(settings: deps.settings) } label: {
                        LabeledContent {
                            Text(deps.settings.accentTheme.name)
                        } label: {
                            Label("Accent color", systemImage: "paintpalette")
                        }
                    }
                }
                AutoFinishSection(settings: deps.settings)
                Section {
                    Toggle(isOn: Binding(get: { deps.settings.expandIslandInBackground }, set: { deps.settings.expandIslandInBackground = $0 })) {
                        Label("Expand Dynamic Island", systemImage: "capsule")
                    }
                } footer: {
                    Text("When you leave Oko mid-conversation, the Dynamic Island opens for a moment, and again at each new step, so you can follow along and Stop is within reach.")
                }
                Section {
                    NavigationLink { ActivationHelpView() } label: {
                        Label("Quick access", systemImage: "button.horizontal.top.press")
                    }
                    NavigationLink { PermissionsView(permissions: deps.permissions) } label: {
                        Label("Permissions", systemImage: "lock.shield")
                    }
                    NavigationLink { PrivacyView() } label: {
                        Label("Privacy", systemImage: "hand.raised")
                    }
                }
                Section {
                    NavigationLink { AccountView(deps: deps) } label: {
                        Label("Account", systemImage: "person.crop.circle")
                    }
                    NavigationLink { AboutView(config: deps.config) } label: {
                        Label("About", systemImage: "info.circle")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: Auto-finish

/// Whether listening ends on its own after a pause, and how long that pause is.
struct AutoFinishSection: View {
    let settings: SettingsStore

    private var delay: Binding<Double> {
        Binding(
            get: { Double(SettingsStore.clampedAutoFinishDelay(settings.autoFinishDelay)) },
            set: { settings.autoFinishDelay = SettingsStore.clampedAutoFinishDelay(Int($0.rounded())) }
        )
    }

    private var range: ClosedRange<Double> {
        Double(SettingsStore.autoFinishDelayRange.lowerBound)...Double(SettingsStore.autoFinishDelayRange.upperBound)
    }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { settings.autoFinishListening }, set: { settings.autoFinishListening = $0 })) {
                Label("Finish automatically", systemImage: "waveform.badge.checkmark")
            }
            if settings.autoFinishListening {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("Wait after speech") {
                        Text(Self.seconds(settings.autoFinishDelay))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                    Slider(value: delay, in: range, step: 1) {
                        Text("Wait after speech")
                    } minimumValueLabel: {
                        Text(Self.seconds(SettingsStore.autoFinishDelayRange.lowerBound))
                    } maximumValueLabel: {
                        Text(Self.seconds(SettingsStore.autoFinishDelayRange.upperBound))
                    }
                    .foregroundStyle(.secondary)
                    .font(.footnote)
                }
                .animation(.snappy, value: settings.autoFinishDelay)
                .sensoryFeedback(.selection, trigger: settings.autoFinishDelay)
            }
        } footer: {
            Text("When nothing new has been said for this long, Oko sends your request without waiting for Stop.")
        }
        .animation(.default, value: settings.autoFinishListening)
    }

    /// "2 s" in the iPhone's language.
    private static func seconds(_ value: Int) -> String {
        Duration.seconds(value).formatted(.units(allowed: [.seconds], width: .abbreviated))
    }
}

// MARK: Accent color

struct AccentColorView: View {
    let settings: SettingsStore

    var body: some View {
        Form {
            Section {
                AccentThemePicker(settings: settings)
            }
        }
        .navigationTitle("Accent color")
    }
}

struct AccentThemePicker: View {
    let settings: SettingsStore

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 12)], spacing: 16) {
            ForEach(AccentTheme.allCases) { theme in
                let selected = settings.accentTheme == theme
                Button {
                    settings.accentTheme = theme
                } label: {
                    VStack(spacing: 6) {
                        Circle()
                            .fill(AngularGradient(colors: theme.palette + [theme.palette[0]], center: .center))
                            .overlay(Circle().fill(theme.glow).padding(7))
                            .frame(width: 44, height: 44)
                            .padding(4)
                            .overlay {
                                if selected { Circle().strokeBorder(.primary, lineWidth: 2) }
                            }
                            .shadow(color: theme.glow.opacity(selected ? 0.8 : 0), radius: 10)
                        Text(theme.name)
                            .font(.caption)
                            .foregroundStyle(selected ? .primary : .secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 8)
        .animation(.snappy, value: settings.accentTheme)
        .sensoryFeedback(.selection, trigger: settings.accentTheme)
    }
}

// MARK: Music while listening

struct MusicDuringSessionView: View {
    let settings: SettingsStore

    var body: some View {
        Form {
            Section {
                MusicDuringSessionRow(
                    title: "Duck music",
                    detail: "Music keeps playing quietly while you talk to Oko.",
                    selected: settings.musicDuringSession == .duck
                ) { settings.musicDuringSession = .duck }
                MusicDuringSessionRow(
                    title: "Pause music",
                    detail: "Music stops while you talk to Oko and continues when the conversation ends, unless you asked Oko to play or pause music.",
                    selected: settings.musicDuringSession == .pause
                ) { settings.musicDuringSession = .pause }
            }
        }
        .navigationTitle("While Oko listens")
    }
}

private struct MusicDuringSessionRow: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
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
        .accessibilityAddTraits(selected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: selected) { _, now in now }
    }
}

extension MusicDuringSession {
    /// The value on the Settings row, kept short so it fits beside the label.
    var shortName: LocalizedStringKey {
        switch self {
        case .duck: "Ducking"
        case .pause: "Pausing"
        }
    }
}

// MARK: Language

struct LanguageView: View {
    let deps: AppDependencies

    var body: some View {
        Form {
            Section {
                ForEach(AssistantLanguage.allCases) { language in
                    LanguageRow(language: language, settings: deps.settings)
                }
            } header: {
                // Explanation sits in the header so it stays visible as the list grows.
                VStack(alignment: .leading, spacing: 4) {
                    Text("Assistant language")
                    Text("Oko listens and replies in this language. The app's interface follows your iPhone language settings.")
                        .font(.footnote)
                        .fontWeight(.regular)
                        .textCase(nil)
                }
            }
        }
        .navigationTitle("Language")
        .onChange(of: deps.settings.assistantLanguage) {
            deps.recognitionHints.invalidate()
        }
        .onDisappear {
            // The model downloads after leaving, and keeps going in the background.
            // A different language cancels the download in progress.
            deps.speechAssets.prepareInBackground(for: deps.settings.assistantLanguage)
        }
    }
}

// MARK: Voice

struct VoiceView: View {
    let deps: AppDependencies

    var body: some View {
        Form {
            Section {
                Toggle("Spoken replies", isOn: Binding(get: { deps.settings.spokenReplies }, set: { deps.settings.spokenReplies = $0 }))
            } footer: {
                Text("When off, replies appear as text only.")
            }
            Section("Voice") {
                VoiceList(deps: deps)
            }
        }
        .navigationTitle("Voice")
    }
}

// MARK: Quick access, privacy, about

struct ActivationHelpView: View {
    var body: some View {
        ScrollView {
            ActivationHelpContent()
                .padding()
        }
        .navigationTitle("Quick access")
    }
}

struct PrivacyView: View {
    var body: some View {
        List {
            Label("Speech is transcribed on this iPhone.", systemImage: "iphone")
            Label("The request text goes to Claude (Anthropic) through Oko's server. Reply text goes to ElevenLabs to generate the voice.", systemImage: "network")
            Label("Calendar, contacts, location, and shortcut data are sent only when needed for a request, and every time it happens a “Shared” chip appears.", systemImage: "eye")
            Label("Oko keeps no history, on the phone or on its server.", systemImage: "clock.arrow.circlepath")
            Label("The server stores only a device-security key and, if applicable, account suspensions.", systemImage: "key")
        }
        .navigationTitle("Privacy")
    }
}

struct AboutView: View {
    let config: AppConfig

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        List {
            LabeledContent("Version", value: version)
            if let url = config.privacyPolicyURL {
                Link("Privacy Policy", destination: url)
            }
            Section("Open-source licenses") {
                Text("OkoKit and OkoNameMatch are part of Oko. Oko uses Apple frameworks only and links no third-party SDKs.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("About")
    }
}

// MARK: Permissions

struct PermissionsView: View {
    let permissions: PermissionCenter

    var body: some View {
        List {
            ForEach(PermissionCenter.Kind.allCases) { kind in
                PermissionRow(kind: kind, permissions: permissions)
            }
        }
        .navigationTitle("Permissions")
        .task { await permissions.refresh() }
    }
}

// MARK: Account

struct AccountView: View {
    let deps: AppDependencies
    @State private var confirmDelete = false
    @State private var isDeleting = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                Label("Signed in with Apple", systemImage: "apple.logo")
            }
            Section {
                Button("Sign Out") { deps.auth.signOut(wipe: false) }
            }
            Section {
                Button("Delete Account", role: .destructive) { confirmDelete = true }
                    .disabled(isDeleting)
            } footer: {
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Account")
        .overlay {
            if isDeleting { ProgressView() }
        }
        .alert("Delete your account?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { Task { await deleteAccount() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletion is permanent. Your settings and shortcut mappings on this iPhone will also be erased.")
        }
    }

    /// Fresh SIWA authorization → `POST /delete-account` → full local wipe.
    private func deleteAccount() async {
        isDeleting = true
        defer { isDeleting = false }
        errorMessage = nil
        do {
            let code = try await deps.auth.reauthorizeForDeletion()
            try await deps.relay.deleteAccount(appleAuthorizationCode: code)
            deps.auth.signOut(wipe: true)
        } catch {
            errorMessage = String(localized: "The account could not be deleted. Try again.")
        }
    }
}

// MARK: Calendars & Reminders

struct CalendarsRemindersView: View {
    let deps: AppDependencies
    @State private var refreshID = UUID()

    private var store: EKEventStore { deps.eventStore }

    var body: some View {
        Form {
            CalendarSection(type: .event, deps: deps, refresh: { refreshID = UUID() })
            CalendarSection(type: .reminder, deps: deps, refresh: { refreshID = UUID() })
        }
        .id(refreshID)
        .navigationTitle("Calendars & Reminders")
        .onDisappear { deps.recognitionHints.invalidate() }
    }
}

private struct CalendarSection: View {
    let type: EKEntityType
    let deps: AppDependencies
    let refresh: () -> Void

    private var settings: SettingsStore { deps.settings }
    private var allowedIds: [String]? { type == .event ? settings.allowedCalendarIds : settings.allowedReminderListIds }

    var body: some View {
        let hasAccess = EKEventStore.authorizationStatus(for: type) == .fullAccess
        if !hasAccess {
            Section(type == .event ? "Calendars Oko can use" : "Reminder lists Oko can use") {
                Text(type == .event ? "Oko needs full calendar access to read and add events." : "Oko needs full reminders access to read and add reminders.")
                    .foregroundStyle(.secondary)
                Button("Allow access") {
                    Task {
                        await deps.permissions.request(type == .event ? .calendars : .reminders)
                        refresh()
                    }
                }
            }
        } else {
            let calendars = deps.eventStore.calendars(for: type)
            let grouped = Dictionary(grouping: calendars) { $0.source?.title ?? "" }
            ForEach(grouped.keys.sorted(), id: \.self) { source in
                Section {
                    ForEach(grouped[source] ?? [], id: \.calendarIdentifier) { calendar in
                        Toggle(isOn: binding(for: calendar, all: calendars)) {
                            HStack {
                                Circle()
                                    .fill(Color(cgColor: calendar.cgColor))
                                    .frame(width: 10, height: 10)
                                    .accessibilityHidden(true)
                                Text(calendar.title)
                            }
                        }
                    }
                } header: {
                    Text(type == .event ? "Calendars Oko can use — \(source)" : "Reminder lists Oko can use — \(source)")
                }
            }
            Section {
                let writable = EventKitSupportView.allowedWritable(type: type, deps: deps)
                Picker(type == .event ? "Default for new events" : "Default for new reminders", selection: defaultBinding(writable)) {
                    ForEach(writable, id: \.calendarIdentifier) { calendar in
                        Text(calendar.title).tag(Optional(calendar.calendarIdentifier))
                    }
                }
            }
        }
    }

    private func binding(for calendar: EKCalendar, all: [EKCalendar]) -> Binding<Bool> {
        Binding {
            allowedIds?.contains(calendar.calendarIdentifier) ?? true
        } set: { isOn in
            // Once the user toggles anything, the explicit set is stored (Assumption A31).
            var ids = Set(allowedIds ?? all.map(\.calendarIdentifier))
            if isOn { ids.insert(calendar.calendarIdentifier) } else { ids.remove(calendar.calendarIdentifier) }
            if type == .event {
                settings.allowedCalendarIds = Array(ids)
            } else {
                settings.allowedReminderListIds = Array(ids)
            }
        }
    }

    private func defaultBinding(_ writable: [EKCalendar]) -> Binding<String?> {
        Binding {
            let stored = type == .event ? settings.defaultCalendarId : settings.defaultReminderListId
            if let stored, writable.contains(where: { $0.calendarIdentifier == stored }) { return stored }
            let system = type == .event ? deps.eventStore.defaultCalendarForNewEvents : deps.eventStore.defaultCalendarForNewReminders()
            if let system, writable.contains(where: { $0.calendarIdentifier == system.calendarIdentifier }) { return system.calendarIdentifier }
            return writable.first?.calendarIdentifier
        } set: { value in
            if type == .event { settings.defaultCalendarId = value } else { settings.defaultReminderListId = value }
        }
    }
}

private enum EventKitSupportView {
    static func allowedWritable(type: EKEntityType, deps: AppDependencies) -> [EKCalendar] {
        let allowed = type == .event ? deps.settings.allowedCalendarIds : deps.settings.allowedReminderListIds
        return deps.eventStore.calendars(for: type).filter { calendar in
            calendar.allowsContentModifications && (allowed?.contains(calendar.calendarIdentifier) ?? true)
        }
    }
}
