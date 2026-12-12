import SwiftUI

/// Mappings in order: drag to reorder, swipe to delete.
struct ShortcutsListView: View {
    let deps: AppDependencies
    @State private var editing: ShortcutMapping?

    private var store: MappingStore { deps.mappings }

    var body: some View {
        List {
            Section {
                ForEach(store.mappings) { mapping in
                    Button {
                        editing = mapping
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mapping.shortcutName)
                                .foregroundStyle(.primary)
                            Text(mapping.instruction)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                .onDelete { store.delete(at: $0) }
                .onMove { store.move(from: $0, to: $1) }
            } footer: {
                Text("Oko can't see your shortcuts. Type the name exactly as it appears in the Shortcuts app.")
            }
            Section {
                Button {
                    editing = ShortcutMapping(shortcutName: "", instruction: "")
                } label: {
                    Label("Add shortcut", systemImage: "plus")
                }
                .disabled(!store.canAdd)
            }
        }
        .navigationTitle("Shortcuts")
        .toolbar { EditButton() }
        .sheet(item: $editing) { mapping in
            ShortcutEditorView(deps: deps, mapping: mapping)
        }
        .onDisappear { deps.recognitionHints.invalidate() }
    }
}

/// Editor with the exact-name Test button.
struct ShortcutEditorView: View {
    let deps: AppDependencies
    @State private var draft: ShortcutMapping
    @State private var takesInput: Bool
    @State private var inputDescription: String
    @State private var useWritingStyle: Bool
    @State private var testInput = ""
    @State private var testResult: ShortcutRunOutcome?
    @State private var isTesting = false
    @Environment(\.dismiss) private var dismiss

    init(deps: AppDependencies, mapping: ShortcutMapping) {
        self.deps = deps
        _draft = State(initialValue: mapping)
        _takesInput = State(initialValue: mapping.input != nil)
        _inputDescription = State(initialValue: mapping.input?.description ?? "")
        _useWritingStyle = State(initialValue: mapping.input?.useWritingStyle ?? false)
    }

    private var candidate: ShortcutMapping {
        var mapping = draft
        mapping.input = takesInput ? .init(description: inputDescription, useWritingStyle: useWritingStyle) : nil
        return mapping
    }

    private var canTest: Bool {
        !draft.shortcutName.trimmingCharacters(in: .whitespaces).isEmpty && !isTesting && !AppModel.shared.session.isSessionActive
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Shortcut name", text: $draft.shortcutName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Shortcut name")
                } footer: {
                    Text("Exactly as it appears in the Shortcuts app.")
                }
                Section("What it does") {
                    TextField("e.g. Turns on the living room lights", text: $draft.instruction, axis: .vertical)
                        .lineLimit(2...5)
                }
                Section {
                    Toggle("Takes input", isOn: $takesInput)
                    if takesInput {
                        TextField("e.g. item to add to the grocery list", text: $inputDescription)
                        Toggle("Write input in my style", isOn: $useWritingStyle)
                    }
                    Toggle("Ask before running", isOn: $draft.askBeforeRunning)
                } footer: {
                    if takesInput {
                        if deps.settings.effectiveWritingSamples.isEmpty {
                            Text("For shortcuts that send text to someone, such as a post or a message. Add samples in Settings › Writing style first.")
                        } else {
                            Text("For shortcuts that send text to someone, such as a post or a message. When it's off, Oko writes the input plainly.")
                        }
                    }
                }
                Section {
                    if takesInput {
                        TextField("Test input", text: $testInput)
                    }
                    Button {
                        Task { await runTest() }
                    } label: {
                        HStack {
                            Text("Test")
                            if isTesting { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!canTest)
                    if let testResult {
                        TestResultPanel(outcome: testResult)
                    }
                }
                Section {
                    Text("To send data back to Oko, add the “Return Result to Oko” action as the last action of the shortcut. To read Oko's input, use the Shortcut Input or the “Get Input from Oko” action.")
                        .font(.footnote)
                    Button("Open Shortcuts") {
                        if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
                    }
                } header: {
                    Text("Help")
                }
            }
            .navigationTitle(draft.shortcutName.isEmpty ? String(localized: "New shortcut") : draft.shortcutName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        deps.mappings.upsert(candidate)
                        dismiss()
                    }
                    .disabled(!candidate.isValid)
                }
            }
        }
    }

    private func runTest() async {
        isTesting = true
        testResult = nil
        // "Ask before running" is not applied: the user tapped Test.
        let input = takesInput ? testInput.nilIfBlank : nil
        testResult = await deps.shortcutRunner.run(name: draft.shortcutName.trimmingCharacters(in: .whitespacesAndNewlines), input: input, purpose: .test)
        isTesting = false
    }
}

private struct TestResultPanel: View {
    let outcome: ShortcutRunOutcome

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch outcome {
            case .notFound:
                Label("Shortcut not found. Check that the name matches exactly.", systemImage: "questionmark.circle")
            case .nothing:
                Label("Shortcut ran but returned nothing to Oko.", systemImage: "checkmark.circle")
                tip
            case .data(let text, let source):
                Label("Shortcut returned data:", systemImage: "checkmark.circle.fill")
                Text(String(text.prefix(500)))
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                Text(source == .intent ? "via Return Result to Oko" : "via shortcut output")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.fill.tertiary, in: .capsule)
                if source == .xSuccess { tip }
            case .failed(let message):
                Label("Shortcut failed: \(message)", systemImage: "xmark.octagon")
            case .timeout:
                Label("Shortcut failed: \(String(localized: "Shortcut not found or not responding"))", systemImage: "xmark.octagon")
            case .cancelled:
                Label("Shortcut failed: \(String(localized: "Cancelled"))", systemImage: "xmark.octagon")
            case .appMissing:
                Label("Shortcut failed: \(String(localized: "The Shortcuts app is not installed."))", systemImage: "xmark.octagon")
            }
        }
        .font(.callout)
    }

    private var tip: some View {
        Text("Add 'Return Result to Oko' as the last action to send data back.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}
