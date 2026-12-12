import Foundation
import OkoKit

// MARK: run_shortcut

struct RunShortcutExecutor: ToolExecutor {
    struct Input: Decodable {
        let shortcut: String
        let input: String?
    }

    let name = ToolName.runShortcut
    static let maxOutput = 4_000

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            if let text = input.input, text.count > 1000 { return ToolFailure(.invalidArguments, "input is longer than 1000 characters.") }
            return nil
        } catch {
            return error
        }
    }

    /// `s1…sN` → mapping (handles follow the frozen mapping order).
    static func mapping(for handle: String, in mappings: [ShortcutMapping]) -> ShortcutMapping? {
        guard handle.wholeMatch(of: /s\d{1,2}/) != nil, let index = Int(handle.dropFirst()), (1...mappings.count).contains(index) else { return nil }
        return mappings[index - 1]
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        guard let mapping = Self.mapping(for: input.shortcut, in: context.mappings) else {
            return .failure(call, ToolFailure(.notFound, "Unknown shortcut handle."))
        }
        // Input is passed only if the mapping declares one.
        let passedInput = mapping.input != nil ? input.input?.nilIfBlank : nil

        if mapping.askBeforeRunning {
            var lines = [mapping.shortcutName]
            if let passedInput { lines.append(String(localized: "Input: \(passedInput)")) }
            let approved = await context.presenter?.requestConfirmation(ConfirmationRequest(
                icon: .shortcut, title: String(localized: "Run shortcut?"), lines: lines,
                confirmTitle: String(localized: "Run"), destructive: false
            )) ?? false
            guard approved else { return .declined(call) }
        }

        context.presenter?.showProgress(context.progressLabel(for: .runShortcut))
        let outcome = await context.shortcutRunner.run(name: mapping.shortcutName, input: passedInput, purpose: .tool)
        switch outcome {
        case .data(let output, let source):
            let truncated = output.count > Self.maxOutput
            var result = ToolOutcome.success(call, fields: [
                "output": .string(String(output.prefix(Self.maxOutput))),
                "truncated": .bool(truncated),
                "source": .string(source.rawValue),
            ], disclosure: Disclosure(summary: String(localized: "Shared: output of '\(mapping.shortcutName)'"), payloadJSON: ""))
            result.needsModel = true
            return result
        case .nothing:
            return .success(call, confirmation: context.strings.format("tool.run_shortcut.confirmation", mapping.shortcutName))
        case .cancelled:
            return .declined(call)
        case .notFound:
            return .failure(call, ToolFailure(.notFound, "No shortcut with that exact name."))
        case .failed(let message):
            return .failure(call, ToolFailure(.shortcutFailed, String(message.prefix(300))))
        case .timeout:
            return .failure(call, ToolFailure(.timeout, "The shortcut did not finish within 60 seconds."))
        case .appMissing:
            return .failure(call, ToolFailure(.unavailable, "shortcuts_app_missing"))
        }
    }
}
