import XCTest
@testable import Mikrofon

final class VocabularyArrowTests: XCTestCase {
    func testMixedArrowsUseFirstAliasAndLastSpellingAcrossLineEndings() {
        let source = "\tgit hub   →\tGitHub \t\r\n→ CLI\u{b}one->→First\u{c}two→skip->Second\r" +
            "three→→Third\nleft-->ignored→Dash\nright-→Hyphen\nempty→ \t\nunused→drop->"
        let expected = ["GitHub", "CLI", "First", "Second", "Third", "Dash", "Hyphen"]
        XCTAssertEqual(Vocabulary.hints(source), expected)
        let full = Vocabulary(source)
        XCTAssertEqual(full.keywords, expected)
        XCTAssertEqual(full.apply(to: "git hub cli one two three left- right- skip ignored empty unused"),
                       "GitHub CLI First Second Third Dash Hyphen skip ignored empty unused")
    }

    func testSparseArrowHintsKeepLengthLimitAndLocalAliases() {
        let first = (1...99).map { "Term\($0)" }
        let limit = String(repeating: "x", count: 100)
        let source = first.joined(separator: "\n") + "\n" +
            String(repeating: "dup→Term1\r\nlocal→<tag>\nblank→\t\n", count: 200) +
            "long→\(limit)x\nlast→ \(limit) \nlate→LocalOnly"
        XCTAssertEqual(Vocabulary.hints(source), first + [limit])
        let full = Vocabulary(source)
        XCTAssertEqual(full.keywords, first + [limit])
        XCTAssertEqual(full.apply(to: "dup local long last late"), "Term1 <tag> \(limit)x \(limit) LocalOnly")
    }

    func testOtherUnicodeFallsBackForTheEntireRowAndKeepsOriginalBytes() {
        let decomposed = "Cafe\u{301}"
        let source = "first→One\u{85}coffee → \u{a0}\(decomposed)\u{2003}\u{2028}" +
            "second→Café\u{2029}東京→Tokyo\nfinal→End"
        let expected = ["One", decomposed, "Tokyo", "End"].map { Array($0.utf8) }
        let bridged = NSString(characters: Array(source.utf16), length: source.utf16.count) as String
        for text in [source, bridged] {
            XCTAssertEqual(Vocabulary.hints(text).map { Array($0.utf8) }, expected)
            let full = Vocabulary(text)
            XCTAssertEqual(full.keywords.map { Array($0.utf8) }, expected)
            XCTAssertEqual(Array(full.apply(to: "first coffee second 東京 final").utf8),
                           Array("One \(decomposed) Café Tokyo End".utf8))
        }
    }
}
