import Foundation
import UIKit

/// Tracks protected-data availability (device locked/unlocked).
final class LockStateMonitor {
    private var waiters: [CheckedContinuation<Bool, Never>] = []
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeAll(true) }
        })
    }

    var isProtectedDataAvailable: Bool {
        UIApplication.shared.isProtectedDataAvailable
    }

    /// Waits up to `timeout` for an unlock. Returns true if the device unlocked in time.
    func waitForUnlock(timeout: Duration = .seconds(30)) async -> Bool {
        if isProtectedDataAvailable { return true }
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.resumeAll(false)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { waiters.append($0) }
    }

    private func resumeAll(_ value: Bool) {
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume(returning: value) }
    }
}
