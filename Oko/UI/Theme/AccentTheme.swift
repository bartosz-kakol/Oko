import OkoKit
import SwiftUI

// The colors live in OkoKit so the Live Activity can draw them too.

extension AccentTheme {
    var name: LocalizedStringResource {
        switch self {
        case .mint: "Mint"
        case .lavender: "Lavender"
        case .peach: "Peach"
        case .sky: "Sky"
        case .rose: "Rose"
        case .lime: "Lime"
        }
    }
}

extension EnvironmentValues {
    @Entry var accentTheme: AccentTheme = .default
}

extension ShapeStyle where Self == Color {
    /// Text and symbols drawn on top of the tint (white on the deep shade, black on the pastel).
    static var onTint: Color { Color(uiColor: .systemBackground) }
}
