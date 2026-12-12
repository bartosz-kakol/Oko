import AppIntents
import OkoKit
import SwiftUI
import WidgetKit

/// Lock Screen / Control Center control that runs `StartListeningIntent`.
struct StartListeningControl: ControlWidget {
    static let kind = "pl.bartekk.Oko.start-listening"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: StartListeningIntent()) {
                Label("Oko", systemImage: "eye")
            }
        }
        .displayName("Talk to Oko")
        .description("Start a voice request.")
    }
}
