import AppKit
import CoreText
import NeurovaDomain
import SwiftUI

/// Spacing, radius and motion tokens.
enum Metrics {
    static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32
    static let cardRadius: CGFloat = 22
    static let buttonRadius: CGFloat = 14
    static let lip: CGFloat = 5
}

enum Motion {
    static let press = Animation.spring(response: 0.18, dampingFraction: 0.6)
    static let pop = Animation.spring(response: 0.35, dampingFraction: 0.55)
}

// MARK: Typography

enum TextStyle: Sendable {
    case display, title, headline, body, callout, caption

    var size: CGFloat {
        switch self {
        case .display: 34; case .title: 24; case .headline: 17; case .body: 15; case .callout: 13; case .caption: 11.5
        }
    }

    var weight: NSFont.Weight {
        switch self {
        case .display: .heavy; case .title: .bold; case .headline: .semibold
        case .body: .regular; case .callout: .medium; case .caption: .medium
        }
    }
}

/// Fonts: SF Rounded for English UI (playful), Vazirmatn for Persian UI.
/// English fonts cascade to Vazirmatn so Persian names inside English UI still render beautifully.
@MainActor
enum Typography {
    private static var cache: [String: Font] = [:]

    static func registerBundledFonts() {
        let urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
    }

    static func vazirName(_ weight: NSFont.Weight) -> String {
        switch weight {
        case .black: "Vazirmatn-Black"
        case .heavy: "Vazirmatn-ExtraBold"
        case .bold: "Vazirmatn-Bold"
        case .semibold: "Vazirmatn-SemiBold"
        case .medium: "Vazirmatn-Medium"
        default: "Vazirmatn-Regular"
        }
    }

    /// A custom size for content text (cards, questions); Persian text uses Vazirmatn.
    static func font(size: CGFloat, weight: Font.Weight, persian: Bool) -> Font {
        let ns: NSFont.Weight = switch weight {
        case .black: .black; case .heavy: .heavy; case .bold: .bold; case .semibold: .semibold; case .medium: .medium
        default: .regular
        }
        if persian { return .custom(vazirName(ns), size: size * 1.04) }
        let base = NSFont.systemFont(ofSize: size, weight: ns)
        let cascade = base.fontDescriptor.addingAttributes([.cascadeList: [NSFontDescriptor(name: vazirName(ns), size: size)]])
        return Font(NSFont(descriptor: cascade, size: size) ?? base)
    }

    static func font(_ style: TextStyle, language: ResolvedLanguage) -> Font {
        let key = "\(style)-\(language.rawValue)"
        if let f = cache[key] { return f }
        let font: Font
        switch language {
        case .persian:
            // Persian glyphs run slightly smaller optically; nudge the size up.
            font = .custom(vazirName(style.weight), size: style.size * 1.04)
        case .english:
            let base = NSFont.systemFont(ofSize: style.size, weight: style.weight)
            let rounded = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
            let cascade = rounded.addingAttributes([
                .cascadeList: [NSFontDescriptor(name: vazirName(style.weight), size: style.size)],
            ])
            font = Font(NSFont(descriptor: cascade, size: style.size) ?? base)
        }
        cache[key] = font
        return font
    }
}

struct NFont: ViewModifier {
    let style: TextStyle
    @Environment(\.strings) private var strings
    func body(content: Content) -> some View {
        content.font(Typography.font(style, language: strings.language))
    }
}

extension View {
    func nFont(_ style: TextStyle) -> some View { modifier(NFont(style: style)) }
}
