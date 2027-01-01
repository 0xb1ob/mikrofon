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
        // An unused Unicode key forces the original ICU path for the same inputs.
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

    func testSmartPunctuationMatchesICUAcrossBoundariesAndLiteralSymbols() {
        let source = "a -> b\nb -> c\na b -> d\n+ -> plus\n++ -> double\n[a] → Bracket\nN.o -> Dot"
        let vocabulary = Vocabulary(tools + "\n" + source)
        let reference = Vocabulary(source) // Small enough to always use ICU.
        for mark in ["‘", "’", "“", "”", "–", "—"] {
            let input = (0..<128).map { byte in
                let neighbor = String(UnicodeScalar(byte)!)
                return "\(neighbor)A\(mark)a B\(neighbor) \(mark)++\(mark)[A]\(mark)n.O\(mark)"
            }.joined(separator: mark)
            XCTAssertTrue(vocabulary.apply(to: input).utf8.elementsEqual(reference.apply(to: input).utf8), mark)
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
}
