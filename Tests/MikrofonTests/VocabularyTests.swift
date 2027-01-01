import XCTest
@testable import Mikrofon

final class VocabularyTests: XCTestCase {
    private let tools = (0..<300).map { "toolkit \($0) -> ToolKit\($0)" }.joined(separator: "\n")

    func testLargeDictionaryUsesLongestValidMatchAndNeverRescansOutput() {
        let vocabulary = Vocabulary(tools + #"""

        git -> Git
        git hub -> old
        GiT HUB → GitHub
        git hub for -> longest
        GitHub -> recursive
        next -> $1\path
        .net -> .NET
        C++
        """#)
        XCTAssertEqual(vocabulary.apply(to: "gIT Hub FOR! GIT HUB for9. GIT hub2, git hub, GitHub"),
                       "longest! GitHub for9. Git hub2, GitHub, recursive")
        XCTAssertEqual(vocabulary.apply(to: "NEXT/.Net c++! a.net c++17 _c++"), #"$1\path/.NET C++! a.net c++17 _c++"#)
        XCTAssertEqual(vocabulary.apply(to: "toolkit 29, TOOLKIT 299; toolkit 2991"), "ToolKit29, ToolKit299; toolkit 2991")
        XCTAssertEqual(vocabulary.apply(to: ""), "")
    }

    func testLargeDictionaryMatchesICUAcrossASCIIBoundaries() {
        let source = tools + "\na -> b\nb -> c\na b -> d\n+ -> plus\n++ -> double\n[a] → Bracket\nN.o -> Dot"
        let vocabulary = Vocabulary(source)
        // This emoji is outside the indexed ranges and forces the ICU path.
        let reference = Vocabulary(source + "\n🪐")
        for term in ["A", "a B", "++", "[A]", "n.O", "TOOLKIT 18", "toolkit293"] {
            let input = (0..<128).map { byte in
                let neighbor = String(UnicodeScalar(byte)!)
                return "\(neighbor)\(term) \(term)\(neighbor)"
            }.joined(separator: "\r\n")
            XCTAssertEqual(vocabulary.apply(to: input), reference.apply(to: input), term)
        }
    }

    func testSmartPunctuationPreservesBytesAndSeparatesMatches() {
        let vocabulary = Vocabulary(tools + #"""

        git -> Git
        git hub -> GitHub
        git hub for -> longest
        GitHub -> recursive
        next -> $1\path
        git-hub -> hyphen
        i'm -> straight
        """#)
        let input = "‘GIT HUB’—“Git hub FOR”–‘NEXT’—git–hub, I’m, I'M, git-hub\r\n“TOOLKIT 299”—git hub for9"
        let expected = "‘GitHub’—“longest”–‘$1\\path’—Git–hub, I’m, straight, hyphen\r\n“ToolKit299”—GitHub for9"
        XCTAssertEqual(Array(vocabulary.apply(to: input).utf8), Array(expected.utf8))
        XCTAssertEqual(vocabulary.apply(to: "—‘’“”–"), "—‘’“”–")

        let mixed = Vocabulary(tools + "\ngit -> Git\ngit—hub -> joined")
        XCTAssertEqual(mixed.apply(to: "‘GIT—HUB’"), "‘joined’")
    }

    func testIndexedRunsMatchICUAcrossBoundariesAndLiteralSymbols() {
        let source = "a -> b\nb -> c\na b -> d\n+ -> plus\n++ -> double\n[a] → Bracket\nN.o -> Dot"
        let vocabulary = Vocabulary(tools + "\n" + source)
        let reference = Vocabulary(source) // Small enough to always use ICU.
        let marks = "‘’“”–—…«»•©®™€£¥°✨🚀👍🙂😊😂".map(String.init)
        for mark in marks + (0xC0...0xFF).map({ String(UnicodeScalar($0)!) }) {
            let input = (0..<128).map { byte in
                let neighbor = String(UnicodeScalar(byte)!)
                return "\(neighbor)A\(mark)a B\(neighbor) \(mark)++\(mark)[A]\(mark)n.O\(mark)"
            }.joined(separator: mark)
            XCTAssertTrue(vocabulary.apply(to: input).utf8.elementsEqual(reference.apply(to: input).utf8), mark)
        }
    }

    func testLettersBlockTouchingMatchesButSymbolsSeparateThem() {
        let vocabulary = Vocabulary(tools + #"""

        foo -> Bar
        Bar -> recursive
        foo! -> After
        !foo -> Before
        foo bar -> Pair
        f -> Wrong
        r -> Wrong
        jos -> Wrong
        [x] -> $1\path
        """#)
        let input = "Éfoo fooñ foo!ü Ü!FOO José für foo barÉ 🚀FOO BAR©foo!…!Foo\r\n😊[X]🚀üFOO©Foo"
        let expected = "Éfoo fooñ Bar!ü Ü!Bar José für Bar barÉ 🚀Pair©After…Before\r\n😊$1\\path🚀üFOO©Bar"
        XCTAssertTrue(vocabulary.apply(to: input).utf8.elementsEqual(expected.utf8))
    }

    func testSkippedKeysAndComplexScalarsKeepICUMatches() {
        let source = "foo -> Bar\ncoffee -> Café\ncafé -> Espresso\nfoo🚀é -> Joined\nß ü -> Fold\nss -> Short"
        let vocabulary = Vocabulary(tools + "\n" + source)
        let reference = Vocabulary(source)
        for input in ["foo🚀É", "CAFÉ coffee", "SS Ü", "©foo🚀Cafe\u{301} café", "SS Ü fooß ſ K ﬀ",
                      "foo👍🏽foo 🚀\u{FE0F}foo", "foo\u{301} Éfoo\u{200D}🚀foo", "foo©foo für"] {
            XCTAssertTrue(vocabulary.apply(to: input).utf8.elementsEqual(reference.apply(to: input).utf8), input)
        }
    }

    func testOtherUnicodeAfterSmartPunctuationKeepsICUSemantics() {
        let source = "a -> b\nb -> c\nk -> Kelvin\ns -> single\nss -> double\ngit hub -> GitHub"
        let vocabulary = Vocabulary(tools + "\n" + source)
        let reference = Vocabulary(source)
        for suffix in ["K ſ ß", "éA A٣ 漢A", "A\u{301} é e\u{301}", "👩🏽‍💻git hub✨", "“\u{301}a"] {
            let input = "“A”—git hub–\(suffix)‘A’"
            XCTAssertTrue(vocabulary.apply(to: input).utf8.elementsEqual(reference.apply(to: input).utf8), suffix)
        }
    }

    func testLargeDictionaryPreservesUnicodeBoundariesAndLongAliases() {
        let vocabulary = Vocabulary(tools + "\ngit hub -> GitHub\nk -> Kelvin")
        XCTAssertEqual(vocabulary.apply(to: "éGit hub, git hub٣, git hub\u{301}, 漢git hub, ✨git hub✨ K"),
                       "éGit hub, git hub٣, git hub\u{301}, 漢git hub, ✨GitHub✨ Kelvin")
        let long = String(repeating: "a", count: 129)
        XCTAssertEqual(Vocabulary(tools + "\n\(long) -> long").apply(to: long.uppercased()), "long")
        XCTAssertEqual(Vocabulary(tools + "\nCAFÉ -> Coffee").apply(to: "café"), "Coffee")
    }

    func testMixedIndexSkipsOnlyKeysThatCannotMatchIndexedText() throws {
        let plain = (1000..<1300).map { "alias \($0)" }
        func index(_ extra: [String]) -> [[Int]]? {
            Vocabulary.indexLengths((plain + extra).sorted { $0.count > $1.count })?.byInitial
        }
        let lengths = try XCTUnwrap(index([]))
        let mixed = ["café", "東京", "<ño>", "à", "ö", "ø", "ÿ", "一", "\u{9fff}"]
        XCTAssertEqual(index(mixed), lengths)
        for key in ["ß foo", "ſ foo", "ﬀ foo", "cafe\u{301}", "‘foo’", "foo—bar", String(repeating: "a", count: 129)] {
            XCTAssertNil(index(mixed + [key]), key)
        }
        XCTAssertNil(Vocabulary.indexLengths((1000..<1300).map { "東京\($0)" }))
    }

    func testMixedKeysPreserveLocalReplacementsAndUnicodeFallback() {
        let source = #"""
        coffee -> Tea
        coffee shop -> Café
        café -> Espresso
        train -> 東京
        東京 -> Japan
        [local] -> <café>
        .+ -> $1\path
        """#
        let vocabulary = Vocabulary(tools + "\n" + source)
        let reference = Vocabulary(source) // Small enough to always use ICU.
        XCTAssertEqual(vocabulary.apply(to: "COFFEE shop, train, [LOCAL]"), "Café, 東京, <café>")
        XCTAssertEqual(vocabulary.apply(to: "“CAFÉ”—東京"), "“Espresso”—Japan")
        for separator in [" ", "‘", "’", "“", "”", "–", "—"] {
            let input = ["Coffee SHOP", "coffee shop9", "TRAIN", "[Local]", ".+", "_coffee", "coffee2"]
                .joined(separator: separator)
            for suffix in ["", " Café", " cafe\u{301}", " 東京", "\u{301} train", " 漢coffee"] {
                let text = input + suffix
                XCTAssertTrue(vocabulary.apply(to: text).utf8.elementsEqual(reference.apply(to: text).utf8), text)
            }
        }
    }

    func testMixedKeysMatchICUForOverlappingUnicodeLiterals() {
        for (key, input) in [("ß foo", "SS FOO"), ("ſ foo", "S FOO"), ("ﬀ foo", "FF FOO"),
                             ("K foo", "K FOO"), ("‘foo’", "‘FOO’"), ("foo—bar", "FOO—BAR")] {
            let source = "coffee -> Café\nss -> short\ns -> short\nff -> short\nk -> short\nfoo -> inner\n\(key) -> outer"
            let vocabulary = Vocabulary(tools + "\n" + source)
            XCTAssertEqual(vocabulary.apply(to: input), Vocabulary(source).apply(to: input), key)
        }
    }
}
