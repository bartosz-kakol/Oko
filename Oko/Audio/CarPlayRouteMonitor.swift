import AVFoundation
import Foundation
import Observation
import os
import UIKit

/// Whether the phone is connected to CarPlay, judged by the audio route: while CarPlay is
/// connected the system's output is a `.carAudio` port. Needs no CarPlay entitlement. A plain
/// Bluetooth car kit doesn't count; it shows up as a Bluetooth port.
@Observable
final class CarPlayRouteMonitor {
    private(set) var isActive = false

    @ObservationIgnored private let forced: Bool
    /// Kept for the app's lifetime, like the monitor itself.
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    /// `forced` (Debug `-OkoCarPlay`) reports CarPlay as active whatever the route.
    init(forced: Bool = false) {
        self.forced = forced
        refresh()
        let center = NotificationCenter.default
        // Route changes aren't delivered while the app is suspended, so check again on return.
        for name in [AVAudioSession.routeChangeNotification, UIApplication.didBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    private func refresh() {
        let active = forced || AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
        guard active != isActive else { return }
        isActive = active
        Log.audio.info("CarPlay route \(active ? "connected" : "disconnected", privacy: .public)")
    }
}
