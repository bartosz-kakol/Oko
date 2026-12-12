//
//  OkoWidgetsBundle.swift
//  OkoWidgets
//
//  Created by Bartosz Kąkol on 29/10/2026.
//

import AppIntents
import OkoKit
import SwiftUI
import WidgetKit

@main
struct OkoWidgetsBundle: WidgetBundle {
    var body: some Widget {
        StartListeningControl()
        OkoSessionLiveActivity()
        AlarmLiveActivity()
    }
}

/// Makes `StartListeningIntent` / `ToggleSessionIntent` from OkoKit available to the extension.
struct OkoWidgetsAppIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] { [OkoKitAppIntentsPackage.self] }
}
