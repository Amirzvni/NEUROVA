import Foundation

/// Text normalization for search and comparison. Display text is never altered;
/// these functions only produce keys for matching.
public enum PersianText {
    /// Normalizes Arabic/Persian letter variants, digits, diacritics and invisible joiners
    /// so that "كتاب", "کتاب" and "ک‌تاب" match the same key.
    public static func searchKey(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x064A, 0x0649: out.append("\u{06CC}")             // ي ى → ی
            case 0x0643: out.append("\u{06A9}")                     // ك → ک
            case 0x0629: out.append("\u{0647}")                     // ة → ه
            case 0x0623, 0x0625, 0x0671: out.append("\u{0627}")     // أ إ ٱ → ا
            case 0x064B...0x065F, 0x0670: continue                  // harakat, superscript alef
            case 0x0640: continue                                   // tatweel
            case 0x200C, 0x200D, 0x200E, 0x200F: out.append(" ")    // ZWNJ/ZWJ/marks → space
            case 0x06F0...0x06F9: out.append(Unicode.Scalar(scalar.value - 0x06F0 + 0x30)!) // ۰-۹
            case 0x0660...0x0669: out.append(Unicode.Scalar(scalar.value - 0x0660 + 0x30)!) // ٠-٩
            default: out.append(scalar)
            }
        }
        let folded = String(out).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Normalization for text that is stored: Arabic ي/ك become Persian ی/ک. ZWNJ and digits are kept as written.
    public static func normalize(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0x064A, 0x0649: Unicode.Scalar(0x06CC)!
            case 0x0643: Unicode.Scalar(0x06A9)!
            default: scalar
            }
        }))
    }

    /// Converts Latin digits to Persian digits for display in Persian UI.
    public static func persianDigits(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { scalar in
            (0x30...0x39).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0x30 + 0x06F0)! : scalar
        }))
    }

    /// True if the string contains any Arabic-script letter.
    public static func containsArabicScript(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) || (0xFB50...0xFEFF).contains($0.value) }
    }
}
