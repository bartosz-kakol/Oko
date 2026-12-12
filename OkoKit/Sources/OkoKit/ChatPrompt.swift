import Foundation

/// Builds the `/chat` body: the per-call context and the app-owned tool definitions.
/// The proxy owns the system prompt and builds it from the context.
///
/// Prompt caching: the last core tool carries `cache_control`, so the core definitions are cached
/// for everyone; the proxy adds the breakpoint on its static system block. Integration tools
/// (which vary with the user's settings) and `run_shortcut` (which varies with their shortcuts)
/// come after that breakpoint.
public enum ChatPrompt {
    /// A complete request body for the current conversation.
    public static func requestBody(
        language: String,
        now: Date,
        voicePreset: String,
        shortcuts: [ChatShortcut],
        integrations: Set<String> = [],
        musicProvider: String? = nil,
        writingSamples: [String] = [],
        messages: [ChatMessage],
        contract: ToolContract = .bundled,
        timeZone: TimeZone = .current
    ) -> ChatRequestBody {
        ChatRequestBody(
            context: ChatContext(
                language: language,
                localTime: LocalDateTime.string(from: now, timeZone: timeZone),
                voice: voicePreset,
                shortcuts: shortcuts,
                musicProvider: musicProvider,
                writingSamples: writingSamples.isEmpty ? nil : writingSamples
            ),
            tools: tools(contract: contract, shortcuts: shortcuts, integrations: integrations),
            messages: messages
        )
    }

    /// Tool definitions: the core tools in contract order, then the tools of the given
    /// integrations, then `run_shortcut`. `run_shortcut` is sent only when shortcuts exist, with
    /// its `shortcut` parameter restricted to their handles.
    public static func tools(contract: ToolContract = .bundled, shortcuts: [ChatShortcut], integrations: Set<String> = []) -> [JSONValue] {
        let coreTools = contract.tools.filter { $0.name != .runShortcut && $0.integration == nil }
        var result = coreTools.enumerated().map { index, tool in
            definition(tool, cached: index == coreTools.count - 1)
        }
        for tool in contract.tools {
            if let integration = tool.integration, integrations.contains(integration) {
                result.append(definition(tool, cached: false))
            }
        }
        if !shortcuts.isEmpty, var shortcutTool = contract.metadata(for: .runShortcut) {
            if case .object(var schema) = shortcutTool.inputSchema,
               case .object(var properties)? = schema["properties"],
               case .object(var parameter)? = properties["shortcut"] {
                parameter["enum"] = .array(shortcuts.map { .string($0.handle) })
                properties["shortcut"] = .object(parameter)
                schema["properties"] = .object(properties)
                shortcutTool.inputSchema = .object(schema)
            }
            result.append(definition(shortcutTool, cached: false))
        }
        return result
    }

    private static func definition(_ tool: ToolMetadata, cached: Bool) -> JSONValue {
        var object: [String: JSONValue] = [
            "name": .string(tool.name.rawValue),
            "description": .string(tool.description),
            "input_schema": tool.inputSchema,
        ]
        if cached { object["cache_control"] = ["type": "ephemeral"] }
        return .object(object)
    }
}
