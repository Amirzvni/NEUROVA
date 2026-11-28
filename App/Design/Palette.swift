import AppKit
import SwiftUI

/// NEUROVA color tokens. Every brand color has a darker "lip" shade used for the clay 3D edge.
/// Standalone (no app dependencies) so the icon renderer script can compile it too.
enum Palette {
    // Primary: "CORTANA blue"
    static let primary = Color(light: 0x2F7BFF, dark: 0x4F92FF)
    static let primaryLip = Color(light: 0x1A56CC, dark: 0x2563D9)
    static let indigo = Color(light: 0x0F1E4A, dark: 0x0F1E4A)
    static let violet = Color(light: 0x7B5CFA, dark: 0x9A82FF)
    static let violetLip = Color(light: 0x5B3FD6, dark: 0x6B52E0)
    static let teal = Color(light: 0x19C9A8, dark: 0x2EE0BE)
    static let tealLip = Color(light: 0x10997F, dark: 0x17A88C)
    static let coral = Color(light: 0xFF7A59, dark: 0xFF8E70)
    static let coralLip = Color(light: 0xE0563A, dark: 0xD9664A)
    static let sun = Color(light: 0xFFC23D, dark: 0xFFCF5C)
    static let sunLip = Color(light: 0xE09F12, dark: 0xCC9A22)
    static let sky = Color(light: 0x22C3F0, dark: 0x4CD3F7)
    static let skyLip = Color(light: 0x1497BD, dark: 0x1FA3C7)

    static let background = Color(light: 0xF3F7FF, dark: 0x0A1022)
    static let surface = Color(light: 0xFFFFFF, dark: 0x131D36)
    static let surfaceLip = Color(light: 0xDCE6F7, dark: 0x050915)
    static let stroke = Color(light: 0xDFE8F7, dark: 0x23314F)
    static let textPrimary = Color(light: 0x12203A, dark: 0xEEF4FF)
    static let textSecondary = Color(light: 0x5E6B86, dark: 0x9EAACB)

    /// Named accent pairs used by campuses/subjects (stored by name in the DB).
    static func accent(named name: String) -> (fill: Color, lip: Color) {
        switch name {
        case "teal": return (teal, tealLip)
        case "coral": return (coral, coralLip)
        case "sun": return (sun, sunLip)
        case "sky": return (sky, skyLip)
        case "violet": return (violet, violetLip)
        default: return (primary, primaryLip)
        }
    }
}

extension Color {
    /// A color that adapts to light/dark appearance.
    init(light: UInt32, dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
