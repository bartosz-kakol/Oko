@preconcurrency import ActivityKit
import Foundation
import os
import OkoKit
import UIKit

/// Requests the session Live Activity while Oko is in the foreground; iOS only shows it once Oko
/// leaves the foreground mid-session. Updates are coarse and throttled to 1/s.
final class LiveActivityPresenter {
    typealias State = OkoSessionAttributes.ContentState

    private var activity: Activity<OkoSessionAttributes>?
    private var lastState: State?
    private var pendingState: State?
    private var pendingExpanding = false
    private var lastSentAt: ContinuousClock.Instant?
    private var flushTask: Task<Void, Never>?

    /// False when Live Activities are off or the system ended this one, so nothing can be tapped.
    var isRunning: Bool { activity?.activityState == .active }

    func start(phase: State.Phase, accentTheme: AccentTheme) {
        guard activity == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        endOrphans()
        let state = State(phase: phase)
        do {
            activity = try Activity.request(
                attributes: OkoSessionAttributes(accentTheme: accentTheme),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            lastState = state
            lastSentAt = .now
        } catch {
            Log.session.info("Live Activity not started")
        }
    }

    /// Sends only phase or label changes, at most once per second. With `expanding`, the change
    /// also expands the Dynamic Island.
    func update(_ state: State, expanding: Bool = false) {
        guard activity != nil, state != lastState else { return }
        pendingState = state
        pendingExpanding = expanding
        let now = ContinuousClock.now
        if let lastSentAt, now - lastSentAt < .seconds(1) {
            guard flushTask == nil else { return }
            flushTask = Task { [weak self] in
                try? await Task.sleep(until: lastSentAt + .seconds(1))
                self?.flush()
            }
            return
        }
        flush()
    }

    private func flush() {
        flushTask = nil
        guard let activity, let state = pendingState, state != lastState else { return }
        pendingState = nil
        lastState = state
        lastSentAt = .now
        let alert = pendingExpanding ? Self.silentAlert(for: state) : nil
        Task { await activity.update(ActivityContent(state: state, staleDate: nil), alertConfiguration: alert) }
    }

    /// Expands the Dynamic Island for a moment with the current state, e.g. as Oko leaves the foreground.
    func expand() {
        guard let activity, let state = pendingState ?? lastState else { return }
        flushTask?.cancel()
        flushTask = nil
        pendingState = nil
        lastState = state
        lastSentAt = .now
        Task { await activity.update(ActivityContent(state: state, staleDate: nil), alertConfiguration: Self.silentAlert(for: state)) }
    }

    /// An alert expands the Dynamic Island. Its title and body only appear where there's no island.
    /// The sound is silent: the session plays its own earcons.
    private static func silentAlert(for state: State) -> AlertConfiguration {
        AlertConfiguration(title: "Oko", body: "\(state.result ?? state.label ?? "")", sound: .named("Silence.caf"))
    }

    /// Ends activities this process doesn't own, e.g. one left behind when Oko was killed
    /// mid-session. iOS keeps those for hours, and their button reaches a process with no session.
    func endOrphans() {
        let orphans = Activity<OkoSessionAttributes>.activities.filter { $0.id != activity?.id }
        guard !orphans.isEmpty else { return }
        Log.session.info("Ending \(orphans.count, privacy: .public) orphaned Live Activities")
        for orphan in orphans {
            Task { await orphan.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Ends immediately in the foreground. In the background the island drops an ended activity
    /// at once, so the result is first shown as an update that expands the island, and the
    /// activity ends after `resultHold`, staying on the Lock Screen a little longer.
    func end(result: State?, inForeground: Bool) {
        flushTask?.cancel()
        flushTask = nil
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        pendingState = nil
        guard !inForeground, let result else {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        let background = BackgroundTask(name: "oko.live-activity-result")
        Task {
            // Stale if Oko is suspended before it ends; `endOrphans` removes it on the next launch.
            let content = ActivityContent(state: result, staleDate: .now.addingTimeInterval(15))
            await activity.update(content, alertConfiguration: Self.silentAlert(for: result))
            try? await Task.sleep(for: Self.resultHold)
            await activity.end(content, dismissalPolicy: .after(.now + 6))
            background.end()
        }
    }

    /// How long a background result stays in the Dynamic Island.
    private static let resultHold: Duration = .seconds(4)
}

/// Keeps the app running briefly in the background; ends itself if iOS runs out of patience.
final class BackgroundTask {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
