import Foundation
import os
import OkoKit
import UIKit

nonisolated enum ShortcutRunPurpose: Sendable {
    case tool
    case test
}

/// The outcome of one shortcut run.
nonisolated enum ShortcutRunOutcome: Sendable, Equatable {
    enum Source: String, Sendable { case intent, xSuccess = "x_success" }
    case data(String, source: Source)
    case nothing
    case cancelled
    case notFound(String)
    case failed(String)
    case timeout
    case appMissing
}

/// Builds `shortcuts://x-callback-url/run-shortcut` URLs.
nonisolated enum ShortcutURLBuilder {
    /// `.urlQueryAllowed` minus `&+=?#`, so nested query strings survive.
    static let allowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&+=?#")
        return set
    }()

    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func callbackURL(scheme: String, runId: String, status: String) -> String {
        "\(scheme)://shortcut-callback?run=\(encode(runId))&status=\(status)"
    }

    static func runURL(name: String, input: String?, runId: String, scheme: String) -> URL? {
        var query = "name=\(encode(name))"
        if let input {
            query += "&input=text&text=\(encode(input))"
        }
        for status in ["success", "error", "cancel"] {
            query += "&x-\(status)=\(encode(callbackURL(scheme: scheme, runId: runId, status: status)))"
        }
        return URL(string: "shortcuts://x-callback-url/run-shortcut?\(query)")
    }

    /// Known "not found" error message fragments (English and Polish).
    static let notFoundPatterns = ["couldn't find", "could not find", "couldn’t find", "not found", "nie można znaleźć", "nie znaleziono"]

    static func isNotFound(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return notFoundPatterns.contains { lowered.contains($0) }
    }

    /// Parses an `oko://shortcut-callback` URL.
    static func parseCallback(_ url: URL) -> (runId: String, status: String, result: String?, errorMessage: String?)? {
        guard url.host() == "shortcut-callback",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let runId = value("run"), let status = value("status") else { return nil }
        return (runId, status, value("result"), value("errorMessage"))
    }
}

/// Tracks the single in-flight shortcut run and correlates callbacks and intent results.
final class ShortcutRunCoordinator {
    static let shared = ShortcutRunCoordinator()

    static let timeout: Duration = .seconds(60)
    static let intentGrace: Duration = .seconds(3)
    static let intentResultMaxAge: TimeInterval = 120
    static let maxIntentResultLength = 16_000

    struct Run {
        let id: String
        let name: String
        let input: String?
        let startedAt: Date
        var intentResult: String?
    }

    private(set) var activeRun: Run?
    private var continuation: CheckedContinuation<ShortcutRunOutcome, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var graceTask: Task<Void, Never>?

    var isRunning: Bool { activeRun != nil }

    /// Runs a shortcut by exact name. At most one run at a time.
    func run(name: String, input: String?, purpose: ShortcutRunPurpose, scheme: String) async -> ShortcutRunOutcome {
        guard activeRun == nil else { return .failed("Another shortcut is running.") }
        let runId = UUID().uuidString
        guard let url = ShortcutURLBuilder.runURL(name: name, input: input, runId: runId, scheme: scheme) else {
            return .failed("Invalid shortcut name.")
        }
        try? FileManager.default.removeItem(at: AppGroup.shortcutInboxURL)
        activeRun = Run(id: runId, name: name, input: input, startedAt: Date())
        guard await UIApplication.shared.open(url) else {
            activeRun = nil
            return .appMissing
        }
        Log.tools.info("Shortcut launched (\(purpose == .test ? "test" : "tool", privacy: .public))")
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: Self.timeout)
                guard !Task.isCancelled else { return }
                self?.complete(.timeout)
            }
        }
    }

    /// `oko://shortcut-callback?run=…&status=…`.
    func handleCallback(_ url: URL) {
        guard let callback = ShortcutURLBuilder.parseCallback(url), let run = activeRun, callback.runId == run.id else { return }
        switch callback.status {
        case "success":
            if let result = run.intentResult {
                complete(.data(result, source: .intent))
            } else if let result = callback.result?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty {
                complete(.data(result, source: .xSuccess))
            } else if let inbox = readInbox(since: run.startedAt) {
                complete(.data(inbox, source: .intent))
            } else {
                complete(.nothing)
            }
        case "error":
            let message = String((callback.errorMessage ?? "").prefix(300))
            complete(ShortcutURLBuilder.isNotFound(message) ? .notFound(message) : .failed(message))
        case "cancel":
            complete(.cancelled)
        default:
            break
        }
    }

    /// Called by `ReturnResultToOkoIntent`.
    func deliver(_ result: String) {
        let text = String(result.prefix(Self.maxIntentResultLength))
        guard var run = activeRun, Date().timeIntervalSince(run.startedAt) <= Self.intentResultMaxAge else {
            // No active run in this process: leave it in the App Group inbox.
            writeInbox(text)
            return
        }
        run.intentResult = text
        activeRun = run
        // If no callback follows within 3 s, complete as "returned data".
        graceTask?.cancel()
        graceTask = Task { [weak self] in
            try? await Task.sleep(for: Self.intentGrace)
            guard !Task.isCancelled, let self, let run = self.activeRun, let result = run.intentResult else { return }
            self.complete(.data(result, source: .intent))
        }
    }

    /// Input of the active run, for `GetOkoInputIntent`.
    var currentInput: String { activeRun?.input ?? "" }

    /// Cancels the in-flight run (session ended).
    func cancel() {
        complete(.cancelled)
    }

    private func complete(_ outcome: ShortcutRunOutcome) {
        timeoutTask?.cancel()
        graceTask?.cancel()
        timeoutTask = nil
        graceTask = nil
        activeRun = nil
        try? FileManager.default.removeItem(at: AppGroup.shortcutInboxURL)
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(returning: outcome)
    }

    // MARK: Inbox

    private struct Inbox: Codable {
        let received_at: Date
        let result: String
    }

    private func writeInbox(_ result: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(Inbox(received_at: Date(), result: result)) {
            try? data.write(to: AppGroup.shortcutInboxURL, options: .atomic)
        }
    }

    /// Reads and immediately deletes the inbox; accepts it only if written during this run.
    private func readInbox(since start: Date) -> String? {
        let url = AppGroup.shortcutInboxURL
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let inbox = try? decoder.decode(Inbox.self, from: data), inbox.received_at >= start.addingTimeInterval(-1) else { return nil }
        return inbox.result.nilIfBlank
    }

    /// Removes a stale inbox on launch (it must never outlive a run).
    func purgeStaleInbox() {
        try? FileManager.default.removeItem(at: AppGroup.shortcutInboxURL)
    }
}

/// Thin wrapper used by the executor and the Test button.
final class ShortcutRunner {
    let scheme: String

    init(scheme: String) {
        self.scheme = scheme
    }

    func run(name: String, input: String?, purpose: ShortcutRunPurpose) async -> ShortcutRunOutcome {
        await ShortcutRunCoordinator.shared.run(name: name, input: input, purpose: purpose, scheme: scheme)
    }
}
