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

    /// Joins names into a breadcrumb ("Campus › Term › Subject") that keeps its order in both
    /// LTR and RTL layouts, even when the names themselves are Persian. Each name is wrapped in
    /// Unicode first-strong isolates so its own direction can't reorder the whole path.
    func path(_ parts: [String]) -> String {
        let mark = language.isRightToLeft ? "\u{200F}" : "\u{200E}"   // explicit paragraph direction (menus ignore isolates)
        return mark + parts.filter { !$0.isEmpty }.map { "\u{2068}\($0)\u{2069}" }.joined(separator: " › ")
    }

    /// Wraps a user-provided name (file name, title) so its own direction can't reorder it (e.g. «اقتصاد کلان.pdf»).
    /// In Persian names, Latin/math runs with their brackets are isolated left-to-right too, so a title such as
    /// «روش هزینه‌ای (GDP = C + G + I + NX)» keeps its parentheses even when it wraps.
    func isolate(_ name: String) -> String {
        guard PersianText.containsArabicScript(name) else { return "\u{2068}\(name)\u{2069}" }
        let runs = name.replacingOccurrences(of: #"[(\[]?[A-Za-z][A-Za-z0-9 +\-=*/^_.,:×−%]*[A-Za-z0-9)\]%]|[(\[]?[A-Za-z]"#,
                                             with: "\u{2066}$0\u{2069}", options: .regularExpression)
        return "\u{2068}\(runs)\u{2069}"
    }

    /// "a, b, c" in English, «الف، ب، ج» in Persian. Each item is isolated, and in Persian the comma is pinned
    /// right-to-left with RLMs so it can't drift to the wrong side of an isolated name.
    func list(_ items: [String]) -> String {
        language.isRightToLeft
            ? items.map(isolate).joined(separator: "\u{200F}،\u{200F} ")
            : items.map(isolate).joined(separator: ", ")
    }

    /// Persian UI uses the Solar Hijri calendar (e.g. ۷ آذر ۱۴۰۵); English uses Gregorian.
    var calendar: Calendar {
        var c = Calendar(identifier: language == .persian ? .persian : .gregorian)
        c.locale = locale
        return c
    }

    func date(_ date: Date, style: Date.FormatStyle.DateStyle = .abbreviated, time: Date.FormatStyle.TimeStyle = .shortened) -> String {
        if style == .complete {
            // The system's "complete" Persian format mixes a Latin comma and an odd order («۱۴۰۵ آذر ۸, یکشنبه»);
            // compose it: «یکشنبه، ۸ آذر ۱۴۰۵».
            let weekday = calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]
            return weekday + (language == .persian ? "، " : ", ") + self.date(date, style: .long, time: time)
        }
        return date.formatted(Date.FormatStyle(date: style, time: time, locale: locale, calendar: calendar, timeZone: .current))
    }
}

extension EnvironmentValues {
    @Entry var strings = Strings(language: .persian)
}
