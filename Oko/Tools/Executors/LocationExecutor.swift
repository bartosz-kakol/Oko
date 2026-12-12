import CoreLocation
import Foundation
import MapKit
import OkoKit
import Synchronization

// MARK: current_location

struct CurrentLocationExecutor: ToolExecutor {
    let name = ToolName.currentLocation
    static let fixTimeout: Duration = .seconds(10)
    static let goodAccuracy: CLLocationAccuracy = 100

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? { nil }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        let status = CLLocationManager().authorizationStatus
        switch status {
        case .denied, .restricted:
            return .failure(call, ToolFailure(.permissionDenied, "Location access is off."))
        case .notDetermined:
            guard await context.ensureForeground() else {
                return .failure(call, ToolFailure(.requiresForeground, "Permission must be granted with Oko on screen."))
            }
        default:
            break
        }
        // Held for the whole session so a fix also works after Oko moves to the background.
        if context.locationSession == nil {
            context.locationSession = CLServiceSession(authorization: .whenInUse)
        }

        let fix: Result<CLLocation, ToolFailure> = await Self.bestFix()
        let location: CLLocation
        switch fix {
        case .success(let value): location = value
        case .failure(let failure): return .failure(call, failure)
        }

        var place: [String: JSONValue] = [:]
        if let request = MKReverseGeocodingRequest(location: location),
           let item = try? await request.mapItems.first {
            if let name = item.name { place["name"] = .string(name) }
            if let short = item.address?.shortAddress { place["street"] = .string(short) }
            if let city = item.addressRepresentations?.cityName { place["city"] = .string(city) }
            if let country = item.addressRepresentations?.regionName { place["country"] = .string(country) }
        }
        func round3(_ value: Double) -> Double { (value * 1000).rounded() / 1000 }
        return .success(call, fields: [
            "place": .object(place),
            "latitude": .double(round3(location.coordinate.latitude)),
            "longitude": .double(round3(location.coordinate.longitude)),
            "accuracy_m": .int(Int(location.horizontalAccuracy.rounded())),
        ], disclosure: Disclosure(summary: String(localized: "Shared: current location"), payloadJSON: ""))
    }

    /// The first update with accuracy ≤ 100 m, or the best one after 10 s.
    private static func bestFix() async -> Result<CLLocation, ToolFailure> {
        let state = Mutex(FixState())
        let accuracy = goodAccuracy
        // The loop ends on a good fix or denial; the timeout keeps whatever was best so far.
        _ = try? await withTimeout(fixTimeout) { () -> Bool in
            for try await update in CLLocationUpdate.liveUpdates() {
                if update.authorizationDenied || update.authorizationDeniedGlobally {
                    state.withLock { $0.denied = true }
                    return true
                }
                if let location = update.location {
                    let done = state.withLock { current -> Bool in
                        if current.best == nil || location.horizontalAccuracy < current.best!.horizontalAccuracy {
                            current.best = location
                        }
                        return location.horizontalAccuracy <= accuracy
                    }
                    if done { return true }
                }
            }
            return true
        }
        let result = state.withLock { $0 }
        if result.denied { return .failure(ToolFailure(.permissionDenied, "Location access is off.")) }
        if let best = result.best { return .success(best) }
        return .failure(ToolFailure(.timeout, "No location fix within 10 seconds."))
    }

    nonisolated private struct FixState: Sendable {
        var best: CLLocation?
        var denied = false
    }
}
