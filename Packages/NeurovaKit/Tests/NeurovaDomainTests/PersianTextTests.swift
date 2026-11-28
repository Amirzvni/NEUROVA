import Testing
@testable import NeurovaDomain

@Suite struct PersianTextTests {
    @Test func arabicAndPersianVariantsMatch() {
        #expect(PersianText.searchKey("كتاب") == PersianText.searchKey("کتاب"))
        #expect(PersianText.searchKey("علي") == PersianText.searchKey("علی"))
        #expect(PersianText.searchKey("أحمد") == PersianText.searchKey("احمد"))
    }

    @Test func zwnjAndSpacesMatch() {
        #expect(PersianText.searchKey("قیمت‌ها") == "قیمت ها")
        #expect(PersianText.searchKey("  می‌خواهم   بروم ") == "می خواهم بروم")
    }

    @Test func diacriticsAndTatweelRemoved() {
        #expect(PersianText.searchKey("كِتَاب") == "کتاب")
        #expect(PersianText.searchKey("اقتـــصاد") == "اقتصاد")
    }

    @Test func digitsUnified() {
        #expect(PersianText.searchKey("فیزیک ۱") == "فیزیک 1")
        #expect(PersianText.searchKey("جلسه ٣") == "جلسه 3")
    }

    @Test func latinIsCaseFolded() {
        #expect(PersianText.searchKey("GDP Real") == "gdp real")
    }

    @Test func persianDigitsForDisplay() {
        #expect(PersianText.persianDigits("Lesson 12") == "Lesson ۱۲")
    }

    @Test func scriptDetection() {
        #expect(PersianText.containsArabicScript("اقتصاد کلان"))
        #expect(!PersianText.containsArabicScript("Macroeconomics"))
    }

    @Test func languageResolution() {
        #expect(AppLanguage.system.resolved(preferred: ["fa-IR", "en-US"]) == .persian)
        #expect(AppLanguage.system.resolved(preferred: ["de-DE", "en-US"]) == .english)
        #expect(AppLanguage.system.resolved(preferred: ["de-DE"]) == .english)
        #expect(AppLanguage.persian.resolved(preferred: ["en"]) == .persian)
        #expect(ResolvedLanguage.persian.isRightToLeft)
    }
}
