import XCTest
@testable import Mikrofon

final class VocabularyPhraseTests: XCTestCase {
    private let padding = (1000..<2200).map { "placeholder \($0)" }

    func testPhraseBudgetCountsDistinctLengthsPerInitial() throws {
        func index(_ keys: [String]) -> [[Int]]? {
            Vocabulary.indexLengths((padding + keys).sorted { $0.count > $1.count })?.byInitial
        }
        let long = String(repeating: "a", count: 512)
        let other = String(repeating: "b", count: 512)
        let sameLength = String(long.dropLast()) + "b"
        let keys = [long, sameLength, other, "alias", "café"]
        let buckets = try XCTUnwrap(index(keys))
        XCTAssertEqual(buckets[Int(UInt8(ascii: "a"))], [512, 5])
        XCTAssertEqual(buckets[Int(UInt8(ascii: "b"))], [512])
        XCTAssertNil(index([long + "b"]))
        XCTAssertNil(index([String(repeating: "é", count: 65)]))

        // The padding keys are 16 characters long. Earlier competing lengths stay on ICU.
        XCTAssertNotNil(index([long, String(repeating: "a", count: 16)]))
        XCTAssertNil(index([long, String(repeating: "a", count: 17)]))
        XCTAssertNil(index([long, String(repeating: "a", count: 129)]))
        // 1...16 excluding 8 adds 128 bytes to a 512-byte probe. One more byte exceeds the budget.
        let full = (1...16).filter { $0 != 8 }.map { String(repeating: "a", count: $0) }
        XCTAssertNotNil(index(full + [long]))
        let over = (1...16).filter { $0 != 7 }.map { String(repeating: "a", count: $0) }
        XCTAssertNil(index(over + [long]))

        let dense = (1...17).map { String(repeating: "!", count: $0) }
        XCTAssertNotNil(index(Array(dense.dropLast()) + [long]))
        XCTAssertNotNil(index(dense)) // Existing short dictionaries keep their original limit.
        XCTAssertNil(index(dense + [long]))
    }

    func testSpokenPhraseAndExpansionMatchICUByteForByte() {
        let phrase = String(repeating: "The team ", count: 56) + "decides."
        XCTAssertEqual(phrase.utf8.count, 512)
        let source = """
        team summary -> \(phrase)
        the team -> Short
        \(phrase) -> Archived
        Archived -> Recursive
        coffee -> Café
        café -> Espresso
        """
        let indexed = Vocabulary((padding + [source]).joined(separator: "\n"))
        let reference = Vocabulary(source) // Small dictionaries always use ICU.
        let upper = phrase.uppercased()
        XCTAssertEqual(indexed.apply(to: "TEAM SUMMARY, \(upper)"), "\(phrase), Archived")
        for input in ["\(upper) \(phrase.dropLast())?", "\(phrase)_ \(upper)9 x\(phrase)",
                      "‘\(upper)’—team summary…coffee", "é\(phrase) \(upper)ñ",
                      "CAFÉ \(upper) \(phrase)\u{301}", "THE TEAM, \(upper)!"] {
            XCTAssertTrue(indexed.apply(to: input).utf8.elementsEqual(reference.apply(to: input).utf8))
        }
    }

    func testRepetitiveOverlapsAndOverBudgetMatchesUseLongestValidKey() {
        let stem = String(repeating: "a.", count: 7) + "a"
        for length in [129, 511, 513] {
            let longest = String(repeating: "a.", count: length / 2) + "a"
            let source = "a -> single\n\(stem) -> short\n\(longest) -> long"
            let vocabulary = Vocabulary((padding + [source]).joined(separator: "\n"))
            let input = "\(longest.uppercased())! \(longest)9 " + String(repeating: "A.", count: 1200)
            XCTAssertTrue(vocabulary.apply(to: input).utf8.elementsEqual(Vocabulary(source).apply(to: input).utf8))
        }
    }
}
