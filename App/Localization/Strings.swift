import Foundation
import NeurovaDomain
import SwiftUI

/// Localized string lookup that follows the in-app language setting (not only the system language).
struct Strings: Sendable {
    let language: ResolvedLanguage
    private let bundle: Bundle

    init(language: ResolvedLanguage) {
        self.language = language
        if let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"), let b = Bundle(path: path) {
            bundle = b
        } else {
            bundle = .main
        }
    }

    func callAsFunction(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: nil)
    }

    func callAsFunction(_ key: String, _ args: CVarArg...) -> String {
        String(format: callAsFunction(key), locale: locale, arguments: args)
    }

    var locale: Locale { Locale(identifier: language == .persian ? "fa_IR" : "en_US") }

    /// Formats a count with the language's digits.
    func number(_ n: Int) -> String {
        let s = String(n)
        return language == .persian ? PersianText.persianDigits(s) : s
    }

    func date(_ date: Date, style: Date.FormatStyle.DateStyle = .abbreviated, time: Date.FormatStyle.TimeStyle = .shortened) -> String {
        date.formatted(Date.FormatStyle(date: style, time: time).locale(locale))
    }
}

extension EnvironmentValues {
    @Entry var strings = Strings(language: .english)
}
