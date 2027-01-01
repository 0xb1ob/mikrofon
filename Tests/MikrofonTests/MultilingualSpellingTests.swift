import XCTest
@testable import Mikrofon

final class MultilingualSpellingTests: XCTestCase {
    private let padding = (1000..<1300).map { "item \($0)" }

    func testSpellingLettersOutsideIndexedInputKeepTheIndex() throws {
        let spellings = ["ตลาด", "проект", "έλεγχος", "한글", "かな", "カナ", "ספר", "كتاب", "हिन्दी", "𐐨"]
        let index = try XCTUnwrap(Vocabulary.indexLengths(padding + spellings))
        XCTAssertEqual(index.excluded, Set(spellings.compactMap { $0.unicodeScalars.first }))
        XCTAssertEqual(index.byInitial, Vocabulary.indexLengths(padding)?.byInitial)

        for key in ["ß", "ſ", "ﬀ", "ﬁ", "ﬂ", "ﬃ", "ﬄ", "ﬅ", "ﬆ", "e\u{301}", "a—b", "🚀"] {
            XCTAssertNil(Vocabulary.indexLengths(padding + spellings + [key]), key)
        }
    }

    func testSpokenAliasesAndActualSpellingsMatchICUInOnePass() {
        let source = """
        local -> Short
        local market -> ตลาด
        ตลาด -> Market
        project -> Проект
        проект -> Plan
        kana -> かな
        かな -> Syllables
        café -> Coffee
        ǰ -> Caron
        """
        let vocabulary = Vocabulary(padding.joined(separator: "\n") + "\n" + source)
        let reference = Vocabulary(source) // Too few keys for indexing.
        XCTAssertEqual(vocabulary.apply(to: "LOCAL MARKET, project, kana"), "ตลาด, Проект, かな")
        XCTAssertEqual(vocabulary.apply(to: "ตลาด, ПРОЕКТ, かな"), "Market, Plan, Syllables")
        for input in ["“Local market”—project🚀kana", "local marketé, Éproject, local market",
                      "CAFÉ local market, cafe\u{301} project", "local ตลาด, ПРОЕКТ project, kanaかな",
                      "J, ǰ, j\u{30C}, j\u{30C}project"] {
            XCTAssertTrue(vocabulary.apply(to: input).utf8.elementsEqual(reference.apply(to: input).utf8), input)
        }
    }

    func testFoldedPhraseCanStillConsumeAShorterAlias() {
        for (fold, ascii) in [("ſ", "S"), ("ﬃ", "FFI"), ("ﬆ", "ST"), ("ẞ", "SS")] {
            let source = "market -> ตลาด\n\(fold) market -> Longer"
            let vocabulary = Vocabulary(padding.joined(separator: "\n") + "\n" + source)
            let input = "\(ascii) MARKET, market"
            XCTAssertEqual(vocabulary.apply(to: input), Vocabulary(source).apply(to: input), fold)
        }
    }
}
