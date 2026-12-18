import Foundation
import Testing
@testable import NeurovaDomain

private func unit(_ id: String, _ text: String, _ type: BlockType = .paragraph, latex: String? = nil) -> ComposeUnit {
    ComposeUnit(id: id, type: type, lang: .fa, text: text, latex: latex,
                sources: [SourceRef(importId: "imp", segmentId: "seg-\(id)", blockId: "b-\(id)")])
}

@Suite struct FaithfulLayerTests {
    @Test func headingsStartSectionsAndOrderIsKept() {
        let blocks = [
            ExtractedBlock(id: "s0-b0", type: .heading, lang: .fa, text: "تولید ناخالص داخلی", confidence: 1),
            ExtractedBlock(id: "s0-b1", type: .paragraph, lang: .fa, text: "تعریف", confidence: 1),
            ExtractedBlock(id: "s1-b0", type: .formula, lang: .math, text: "GDP = C + I", latex: "GDP = C + I", confidence: 1),
            ExtractedBlock(id: "s1-b1", type: .heading, lang: .fa, text: "تورم", confidence: 1),
        ]
        let layer = ContentRules.faithfulLayer(importId: "i", segments: [("seg0", Array(blocks[0...1])), ("seg1", Array(blocks[2...3]))])
        #expect(layer.sections.map(\.title) == ["تولید ناخالص داخلی", "تورم"])
        #expect(layer.blocks.map(\.text) == blocks.map(\.text))                      // nothing reworded, nothing lost
        #expect(layer.blocks[2].sources == [SourceRef(importId: "i", segmentId: "seg1", blockId: "s1-b0")])
    }

    @Test func appendsToExistingLesson() {
        let first = ContentRules.faithfulLayer(importId: "a", segments: [("s", [ExtractedBlock(id: "x", type: .paragraph, lang: .fa, text: "۱", confidence: 1)])])
        let both = ContentRules.faithfulLayer(importId: "b", segments: [("t", [ExtractedBlock(id: "y", type: .paragraph, lang: .fa, text: "۲", confidence: 1)])], appendTo: first)
        #expect(both.blocks.map(\.text) == ["۱", "۲"])
    }
}

@Suite struct CompositionValidatorTests {
    let units = [unit("u1", "GDP = C +", .formula, latex: "GDP = C +"), unit("u2", "I + G", .formula, latex: "I + G"),
                 unit("u3", "مصرف خانوار"), unit("u4", "مصرف خانوار"), unit("u5", "سرمایه‌گذاری بنگاه‌ها")]

    @Test func placedUnitsKeepTheirExactTextTypeAndSources() {
        // CORTANA sends only the structure (D72): one placement for a run of units, one real merge.
        let proposal = [ComposedSection(title: "GDP", blocks: [
            ComposedBlock(type: .formula, lang: .math, text: "GDP = C + I + G", latex: "GDP = C + I + G", from: ["u1", "u2"]),
            ComposedBlock(type: .paragraph, lang: .mixed, text: "", latex: nil, from: ["u3", "u4", "u5"], verbatim: true),
        ])]
        let (lecture, _, report) = CompositionValidator.build(units: units, sections: proposal, enrichment: [])
        #expect(lecture.blocks.map(\.text) == ["GDP = C + I + G", "مصرف خانوار", "مصرف خانوار", "سرمایه‌گذاری بنگاه‌ها"])
        #expect(lecture.blocks.dropFirst().allSatisfy { $0.lang == .fa && $0.type == .paragraph })
        #expect(lecture.blocks[3].sources == units[4].sources)
        #expect(report.restoredSources == 0 && report.revertedToOriginal == 0)
    }

    @Test func mergesFragmentsAndDuplicatesKeepingAllSources() {
        let proposal = [ComposedSection(title: "GDP", blocks: [
            ComposedBlock(type: .formula, lang: .math, text: "GDP = C + I + G", latex: "GDP = C + I + G", from: ["u1", "u2"]),
            ComposedBlock(type: .paragraph, lang: .fa, text: "مصرف خانوار", latex: nil, from: ["u3", "u4"]),
            ComposedBlock(type: .paragraph, lang: .fa, text: "سرمایه‌گذاری بنگاه‌ها", latex: nil, from: ["u5"]),
        ])]
        let (lecture, _, report) = CompositionValidator.build(units: units, sections: proposal, enrichment: [])
        #expect(report.isClean)
        #expect(lecture.blocks.count == 3)
        #expect(lecture.blocks[0].latex == "GDP = C + I + G")
        #expect(lecture.blocks[0].sources.map(\.blockId) == ["b-u1", "b-u2"])
        #expect(Set(lecture.blocks.flatMap(\.sources)).count == 5)              // every handwriting source still referenced
    }

    @Test func inventedLectureContentMovesToEnrichment() {
        let proposal = [ComposedSection(title: nil, blocks: [
            ComposedBlock(type: .paragraph, lang: .fa, text: "مصرف خانوار", latex: nil, from: ["u3", "u4"]),
            ComposedBlock(type: .paragraph, lang: .fa, text: "GDP مهم‌ترین شاخص اقتصاد است.", latex: nil, from: []),
            ComposedBlock(type: .paragraph, lang: .fa, text: "x", latex: nil, from: ["nope"]),
        ])]
        let (lecture, enrichment, report) = CompositionValidator.build(units: units, sections: proposal, enrichment: [])
        #expect(report.movedToEnrichment == 2)
        #expect(!lecture.blocks.contains { $0.text.contains("مهم‌ترین") })
        #expect(enrichment.blocks.contains { $0.text.contains("مهم‌ترین") })
    }

    @Test func missingUnitsAreRestoredInPlace() {
        let proposal = [ComposedSection(title: nil, blocks: [
            ComposedBlock(type: .formula, lang: .math, text: "GDP = C +", latex: "GDP = C +", from: ["u1"]),
            ComposedBlock(type: .paragraph, lang: .fa, text: "سرمایه‌گذاری بنگاه‌ها", latex: nil, from: ["u5"]),
        ])]
        let (lecture, _, report) = CompositionValidator.build(units: units, sections: proposal, enrichment: [])
        #expect(report.restoredSources == 3)
        #expect(lecture.blocks.map(\.text) == ["GDP = C +", "I + G", "مصرف خانوار", "مصرف خانوار", "سرمایه‌گذاری بنگاه‌ها"])
    }

    @Test func rewordedLectureIsRevertedToStudentWords() {
        let proposal = [ComposedSection(title: nil, blocks: [
            ComposedBlock(type: .paragraph, lang: .fa, text: "هزینه‌های مصرفی خانوارها بخش بزرگی از تولید را تشکیل می‌دهد", latex: nil, from: ["u3"]),
        ])]
        let (lecture, _, report) = CompositionValidator.build(units: Array(units[2...2]), sections: proposal, enrichment: [])
        #expect(report.revertedToOriginal == 1)
        #expect(lecture.blocks.first?.text == "مصرف خانوار")
    }

    @Test func enrichmentIsAnchoredAndCapped() {
        let proposal = [ComposedSection(title: nil, blocks: units.map { ComposedBlock(type: $0.type, lang: $0.lang, text: $0.text, latex: $0.latex, from: [$0.id]) })]
        let long = String(repeating: "توضیح ", count: 60)   // over the 40-word minimum allowance
        let extra = [ComposedEnrichment(anchorUnit: "u1", kind: .explanation, text: "C یعنی مصرف.", latex: nil),
                     ComposedEnrichment(anchorUnit: "ghost", kind: .example, text: "x", latex: nil),
                     ComposedEnrichment(anchorUnit: "u2", kind: .example, text: long, latex: nil)]
        let (lecture, enrichment, report) = CompositionValidator.build(units: units, sections: proposal, enrichment: extra)
        #expect(report.droppedUnanchored == 1)
        #expect(report.trimmedEnrichment == 1)
        #expect(enrichment.blocks.map(\.text) == ["C یعنی مصرف."])
        #expect(enrichment.blocks[0].anchorBlockId == lecture.blocks[0].id)
    }

    @Test func noveltyMeasure() {
        #expect(ContentRules.novelty(of: "مصرف خانوار", sources: "مصرف خانوار و دولت") == 0)
        #expect(ContentRules.novelty(of: "كتاب", sources: "کتاب") == 0)      // Arabic/Persian letter variants are the same word
        #expect(ContentRules.novelty(of: "a b c d", sources: "a b") == 0.5)
    }
}
