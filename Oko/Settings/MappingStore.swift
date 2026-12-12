import os
import Foundation
import Observation
import SwiftUI
import OkoKit

/// A user-defined binding of an exact Apple Shortcuts name to an instruction.
nonisolated struct ShortcutMapping: Codable, Identifiable, Hashable, Sendable {
    nonisolated struct InputSpec: Codable, Hashable, Sendable {
        var description: String
        /// The model writes the input in the user's writing style (Settings › Writing style).
        /// Off unless the user turns it on; the model never imitates the user for other inputs.
        var useWritingStyle: Bool

        init(description: String, useWritingStyle: Bool = false) {
            self.description = description
            self.useWritingStyle = useWritingStyle
        }

        private enum CodingKeys: String, CodingKey {
            case description, useWritingStyle
        }

        // Mappings saved before the option existed have no `useWritingStyle`.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            description = try container.decode(String.self, forKey: .description)
            useWritingStyle = try container.decodeIfPresent(Bool.self, forKey: .useWritingStyle) ?? false
        }
    }

    var id: UUID
    /// Exact Shortcuts name, 1–100 chars, stored as typed (only leading/trailing whitespace trimmed).
    var shortcutName: String
    /// What it does / when to use it, 1–300 chars.
    var instruction: String
    var askBeforeRunning: Bool
    /// `nil` = the shortcut takes no input.
    var input: InputSpec?

    init(id: UUID = UUID(), shortcutName: String, instruction: String, askBeforeRunning: Bool = true, input: InputSpec? = nil) {
        self.id = id
        self.shortcutName = shortcutName
        self.instruction = instruction
        self.askBeforeRunning = askBeforeRunning
        self.input = input
    }

    static let nameLimit = 1...100
    static let instructionLimit = 1...300
    static let inputDescriptionLimit = 1...200

    var isValid: Bool {
        let name = shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructionText = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.nameLimit.contains(name.count), Self.instructionLimit.contains(instructionText.count) else { return false }
        if let input {
            return Self.inputDescriptionLimit.contains(input.description.trimmingCharacters(in: .whitespacesAndNewlines).count)
        }
        return true
    }
}

/// Persists shortcut mappings to `shortcut-mappings.json` in the App Group container.
@Observable
final class MappingStore {
    static let maxMappings = 30

    private struct FileFormat: Codable {
        var version: Int
        var mappings: [ShortcutMapping]
    }

    private(set) var mappings: [ShortcutMapping] = []
    @ObservationIgnored private let fileURL: URL

    init(fileURL: URL = AppGroup.shortcutMappingsURL) {
        self.fileURL = fileURL
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder().decode(FileFormat.self, from: data)
        else { return }
        mappings = Array(file.mappings.prefix(Self.maxMappings))
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(FileFormat(version: 1, mappings: mappings))
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Log.session.error("Saving mappings failed")
        }
    }

    var canAdd: Bool { mappings.count < Self.maxMappings }

    func upsert(_ mapping: ShortcutMapping) {
        var cleaned = mapping
        cleaned.shortcutName = mapping.shortcutName.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.instruction = mapping.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if let input = mapping.input {
            cleaned.input = .init(description: input.description.trimmingCharacters(in: .whitespacesAndNewlines), useWritingStyle: input.useWritingStyle)
        }
        if let index = mappings.firstIndex(where: { $0.id == cleaned.id }) {
            mappings[index] = cleaned
        } else if canAdd {
            mappings.append(cleaned)
        }
        save()
    }

    func delete(at offsets: IndexSet) {
        mappings.remove(atOffsets: offsets)
        save()
    }

    func delete(id: UUID) {
        mappings.removeAll { $0.id == id }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        mappings.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// Deletes the file (account deletion / revoked credential).
    func wipe() {
        mappings = []
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: AppGroup.shortcutInboxURL)
    }
}
