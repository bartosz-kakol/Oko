import Foundation

/// The accent colors the user can pick in Settings. Shared so the Live Activity can draw them.
public enum AccentTheme: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case mint
    case lavender
    case peach
    case sky
    case rose
    case lime

    public static let `default` = AccentTheme.mint

    public var id: String { rawValue }

    /// The color itself, a pastel. Used for glows, and as the tint in dark mode.
    var hex: UInt32 {
        switch self {
        case .mint: 0xA9E3D2
        case .lavender: 0xC9B8F5
        case .peach: 0xF6C1A0
        case .sky: 0xA7CDF4
        case .rose: 0xF3AFC8
        case .lime: 0xD4E79E
        }
    }

    /// A deeper shade, so controls and white text stay legible on a white background.
    var deepHex: UInt32 {
        switch self {
        case .mint: 0x2E8C72
        case .lavender: 0x6E54C9
        case .peach: 0xC2622F
        case .sky: 0x2F74C0
        case .rose: 0xC24A78
        case .lime: 0x6E8A1E
        }
    }

    /// The accent plus neighbouring hues, for gradients.
    var paletteHexes: [UInt32] {
        switch self {
        case .mint: [0xA9E3D2, 0x7CC8E8, 0xC9F2A8, 0x5FD3B5]
        case .lavender: [0xC9B8F5, 0xF0A8E0, 0x9DB4FF, 0xB48CF2]
        case .peach: [0xF6C1A0, 0xF7A1B0, 0xFFD98A, 0xF29A6B]
        case .sky: [0xA7CDF4, 0x9EE6E0, 0xB9B0F7, 0x6FB2F0]
        case .rose: [0xF3AFC8, 0xF7C59F, 0xD3A9F5, 0xEE86AE]
        case .lime: [0xD4E79E, 0xA9E3B8, 0xF5E58C, 0xB6D96A]
        }
    }
}

#if os(iOS)
import SwiftUI
import UIKit

extension AccentTheme {
    public var glow: Color { Color(uiColor: UIColor(hex: hex)) }

    /// The app-wide tint: the pastel in dark mode, the deeper shade in light mode.
    public var tint: Color {
        let light = deepHex
        let dark = hex
        return Color(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }

    /// Four colors, the accent first.
    public var palette: [Color] { paletteHexes.map { Color(uiColor: UIColor(hex: $0)) } }
}

extension UIColor {
    public convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
#endif
