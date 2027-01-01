import XCTest
@testable import Mikrofon

final class VocabularyInitializationTests: XCTestCase {
    func testPlainKeysKeepLongestLiteralAndUnicodeBoundaries() {
        let vocabulary = Vocabulary("""
          git -> Git
        Git Hub -> Old
        \tGIT HUB  →  GitHub\t
        git  hub -> TwoSpaces
        git hub 2 -> Version2
        k -> Kelvin
        """)
        XCTAssertEqual(vocabulary.apply(to: "GIT hub 2, Git Hub 20, git  HUB, git\thub"),
                       "Version2, GitHub 20, TwoSpaces, Git\thub")
        XCTAssertEqual(vocabulary.apply(to: "✨git hub 2✨ égit, git\u{301}, K"),
                       "✨Version2✨ égit, git\u{301}, Kelvin")
    }

    func testPresetAndHyphenatedKeysStayLiteral() {
        let vocabulary = Vocabulary(Preset.dictionary + "\nwi-fi 6 -> WiFi6\na-z -> Range\n- -> Dash")
        XCTAssertEqual(vocabulary.apply(to: "✨wi-fi 6, WI-FI, usb-c, A-Z, a, z, -"),
                       "✨WiFi6, Wi-Fi, USB-C, Range, a, z, Dash")
    }

    func testMixedKeysEscapeBothAliasesAndPreferredSpellings() {
        let vocabulary = Vocabulary(#"""
        plain -> Plain
        c plus -> C++
        a.b -> Dot
        [x] -> Bracket
        foo\bar -> Slash
        a|b -> Pipe
        (test)? -> Question
        """#)
        XCTAssertEqual(vocabulary.apply(to: #"PLAIN c++ A.B [X] foo\bar A|B (test)?"#),
                       "Plain C++ Dot Bracket Slash Pipe Question")
        XCTAssertEqual(vocabulary.apply(to: "axb x foobar a b test"), "axb x foobar a b test")
    }

    func testUnicodeKeysSortByCharacterCount() {
        // ICU folds long s to s. The shorter match uses more UTF-8 bytes than the phrase.
        let vocabulary = Vocabulary("ſſſ -> Short\nsss a -> Phrase")
        XCTAssertEqual(vocabulary.apply(to: "SSS A, ſſſ"), "Phrase, Short")
    }

    func testEmptyEntriesProduceNoEmptyAlternative() {
        let empty = Vocabulary(" \t\n -> \nignored -> \n")
        XCTAssertTrue(empty.keywords.isEmpty)
        XCTAssertEqual(empty.apply(to: "ignored!"), "ignored!")
        let vocabulary = Vocabulary(" -> Word\n  \nignored -> \n word 2 -> Pair")
        XCTAssertEqual(vocabulary.apply(to: "word 2, word, ignored"), "Pair, Word, ignored")
    }
}
