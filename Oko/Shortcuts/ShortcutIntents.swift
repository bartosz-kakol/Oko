import AppIntents
import Foundation

/// Add as the last action of a shortcut that Oko runs to send text back.
struct ReturnResultToOkoIntent: AppIntent {
    static let title: LocalizedStringResource = "Return Result to Oko"
    static let description = IntentDescription("Sends text back to Oko. Add it as the last action of a shortcut that Oko runs.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Result")
    var result: String

    init() {}

    static var parameterSummary: some ParameterSummary {
        Summary("Return \(\.$result) to Oko")
    }

    func perform() async throws -> some IntentResult {
        let text = result
        await MainActor.run { ShortcutRunCoordinator.shared.deliver(text) }
        return .result()
    }
}

/// Returns the input Oko passed to the running shortcut.
struct GetOkoInputIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Input from Oko"
    static let description = IntentDescription("Returns the text Oko passed to the shortcut it is running.")
    static let supportedModes: IntentModes = .background

    init() {}

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let input = await MainActor.run { ShortcutRunCoordinator.shared.currentInput }
        return .result(value: input)
    }
}
