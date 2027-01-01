import XCTest
@testable import Mikrofon

final class VocabularyDensityTests: XCTestCase {
    private let plain = (1000..<1300).map { "alias \($0)" }

    private func index(_ keys: [String]) -> Vocabulary.IndexedLengths? {
        Vocabulary.indexLengths(keys.sorted { $0.count > $1.count })
    }

    func testRepeatedLettersDoNotExhaustTheExclusionSet() throws {
        let lengths = try XCTUnwrap(index(plain)).byInitial
        for count in [64, 65, 1000] {
            let mixed = (0..<count).map { $0.isMultiple(of: 2) ? "café\($0)" : "東京\($0)" }
            let result = try XCTUnwrap(index(plain + mixed))
            XCTAssertEqual(result.excluded, ["é", "東"])
            XCTAssertEqual(result.byInitial, lengths)
        }
    }

    func testDistinctLettersAndTotalSkippedBytesAreBounded() {
        let distinct = (0..<1024).map { String(UnicodeScalar(0x4E00 + $0)!) }
        let full = plain + distinct + ["一 more"]
        XCTAssertEqual(index(full)?.excluded.count, 1024)
        XCTAssertNil(index(full + ["é"]))

        let long = (1000..<2024).map { String(repeating: "a", count: 122) + "\($0)é" }
        XCTAssertNotNil(index(plain + long)) // 1,024 × 128 bytes
        XCTAssertNil(index(plain + long + ["é"]))
        XCTAssertNil(index(plain + [long[0] + "x"]))
    }

    func testSkippedKeysCannotInflateTheASCIILengthBudget() {
        let mixed = (0..<9000).map { "東京\($0)" }
        XCTAssertNil(index(mixed))
        XCTAssertNil(index(mixed + plain.prefix(191)))
        XCTAssertNotNil(index(mixed + plain.prefix(192)))
        let punctuation = (1...6).map { String(repeating: "!", count: $0) }
        XCTAssertNotNil(index(mixed + plain + punctuation.dropLast()))
        XCTAssertNil(index(mixed + plain + punctuation))
    }

    func testDenseAliasesStillUseICUWhenKeysCanParticipate() {
        let rows = (0..<1000).map { "branch \($0) -> Café\($0)" }.joined(separator: "\n")
        let source = "branch -> Short\nbranch 999 -> Café999\ncafé999 -> Cup\n東京 -> Tokyo\ntrain -> 東京"
        let vocabulary = Vocabulary(rows + "\n" + source)
        let reference = Vocabulary(source)
        for input in ["BRANCH 999, train", "für “Branch 999”🚀TRAIN", "CAFÉ999 branch 999", "東京 train",
                      "Ébranch 999", "cafe\u{301}999 branch 999"] {
            XCTAssertTrue(vocabulary.apply(to: input).utf8.elementsEqual(reference.apply(to: input).utf8), input)
        }

        let withThai = Vocabulary(rows + "\nตลาด -> Market")
        let thaiReference = Vocabulary("branch 999 -> Café999\nตลาด -> Market")
        for input in ["branch 999", "ตลาด", "branch 999 ตลาด"] {
            XCTAssertTrue(withThai.apply(to: input).utf8.elementsEqual(thaiReference.apply(to: input).utf8), input)
        }

        let dense = plain + (0..<1000).map { "café\($0)" }
        for key in ["ß foo", "ſ foo", "ﬀ foo", "cafe\u{301}", "foo🚀"] {
            XCTAssertNil(index(dense + [key]), key)
        }
    }
}
