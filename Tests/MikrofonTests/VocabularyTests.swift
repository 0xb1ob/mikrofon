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

    func testLargeDictionaryPreservesUnicodeBoundariesAndLongAliases() {
        let vocabulary = Vocabulary(tools + "\ngit hub -> GitHub\nk -> Kelvin")
        XCTAssertEqual(vocabulary.apply(to: "éGit hub, git hub٣, git hub\u{301}, 漢git hub, ✨git hub✨ K"),
                       "éGit hub, git hub٣, git hub\u{301}, 漢git hub, ✨GitHub✨ Kelvin")
        let long = String(repeating: "a", count: 129)
        XCTAssertEqual(Vocabulary(tools + "\n\(long) -> long").apply(to: long.uppercased()), "long")
        XCTAssertEqual(Vocabulary(tools + "\nCAFÉ -> Coffee").apply(to: "café"), "Coffee")
    }
}
