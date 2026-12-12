import Foundation

/// Suspends a tool call until Oko comes to the foreground or the timeout passes.
final class ForegroundWaiter {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var deadline: ContinuousClock.Instant?
    private var timer: Task<Void, Never>?

    /// Returns true if Oko came to the foreground in time.
    func wait(timeout: Duration) async -> Bool {
        resolve(false)
        deadline = .now + timeout
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            timer = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self?.resolve(false)
            }
        }
    }

    /// The deadline also covers a suspended process, where the timer can fire only after the tap.
    func arrived() {
        guard let deadline else { return }
        resolve(ContinuousClock.now < deadline)
    }

    func cancel() {
        resolve(false)
    }

    private func resolve(_ value: Bool) {
        timer?.cancel()
        timer = nil
        deadline = nil
        let pending = continuation
        continuation = nil
        pending?.resume(returning: value)
    }
}
