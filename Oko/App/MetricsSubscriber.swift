import Foundation
import MetricKit
import os

/// Logs MetricKit payloads to the unified log for local inspection. Never uploaded.
final class MetricsSubscriber: NSObject, MXMetricManagerSubscriber {
    static let shared = MetricsSubscriber()

    func start() {
        MXMetricManager.shared.add(self)
    }

    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            let json = String(decoding: payload.jsonRepresentation(), as: UTF8.self)
            Log.metrics.info("MXMetricPayload \(json, privacy: .public)")
        }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let json = String(decoding: payload.jsonRepresentation(), as: UTF8.self)
            Log.metrics.info("MXDiagnosticPayload \(json, privacy: .public)")
        }
    }
}
