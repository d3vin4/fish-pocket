import SwiftUI

// WQTheme — OpenChamber-inspired warm dark / sand light palette and IBM Plex.
// Only presentation lives here; no hardcoded state or fake data.

enum WQTheme {
    static let accent = Color(red: 0.90, green: 0.47, blue: 0.17)

    static var background: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.082, green: 0.075, blue: 0.075, alpha: 1) // #151313
                : UIColor(red: 0.97, green: 0.95, blue: 0.90, alpha: 1)
        })
    }

    static var card: Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.115, green: 0.105, blue: 0.105, alpha: 1)
                : UIColor(red: 1.0, green: 0.99, blue: 0.96, alpha: 1)
        })
    }

    static var separator: Color { Color.primary.opacity(0.10) }
    static var subtle: Color { Color.primary.opacity(0.06) }

    static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .semibold, .bold, .heavy, .black:
            name = "IBMPlexSans-SemiBold"
        case .medium:
            name = "IBMPlexSans-Medium"
        default:
            name = "IBMPlexSans-Regular"
        }
        return .custom(name, size: size)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .semibold, .bold, .heavy, .black:
            name = "IBMPlexMono-SemiBold"
        case .medium:
            name = "IBMPlexMono-Medium"
        default:
            name = "IBMPlexMono-Regular"
        }
        return .custom(name, size: size)
    }
}
