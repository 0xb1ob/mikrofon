import XCTest
@testable import Mikrofon

final class VocabularySetupTests: XCTestCase {
    func testSessionAndCleanupShareOnlyEligibleHints() throws {
        var prefs = Preferences()
        let limit = String(repeating: "🍎", count: 100)
        let rest = (1...95).map { "Term\($0)" }
        prefs.dictionary = "  Alpha \r\n\n say -> middle → Café  \rCafe\u{301}\u{85}alpha\u{2028}" +
            "→ 東京\u{2029}discard → \nlocal -> <local>\n<bad\nbad>\n" +
            "\(limit)x\n\(limit)\u{B}Alpha\u{C}" + rest.joined(separator: "\n") + "\nlate → OnlyLocal"
        let expected = ["Alpha", "Café", "alpha", "東京", limit] + rest
        prefs.instructions = "{{vocabulary}}"
        let client = try AICleanup(endpoint: Endpoint("http://localhost:8123"), key: "")
        let request = try client.request(text: "fixture", settings: prefs)
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
        let messages = try XCTUnwrap(body?["messages"] as? [[String: String]])
        XCTAssertEqual(messages.first?["content"], expected.joined(separator: ", "))
        XCTAssertEqual(try SessionOptions(prefs, key: "fixture").words, expected)
        let full = Vocabulary.compiled(prefs.dictionary)
        XCTAssertEqual(full.keywords, expected)
        XCTAssertEqual(full.apply(to: "say local late"), "Café <local> OnlyLocal")
    }

    @MainActor func testWarmAndEditedTurnsKeepTheirOwnMatchers() async throws {
        let prefix = (1...100).map { "term\($0)" }.joined(separator: "\n")
        var prefs = Preferences()
        prefs.dictionary = prefix + "\nalias → First"
        let old = prefs
        let initial = try SessionOptions(old, key: "fixture")
        prefs.dictionary = prefix + "\nalias → Second"
        let updated = try SessionOptions(prefs, key: "fixture")
        XCTAssertEqual(initial, updated) // A local edit does not require a new connection.
        let fresh = await Vocabulary.prepared(prefs.dictionary)
        let previous = await Vocabulary.prepared(old.dictionary)
        XCTAssertEqual(fresh.apply(to: "alias"), "Second")
        XCTAssertEqual(previous.apply(to: "alias"), "First")
        XCTAssertEqual(try SessionOptions(prefs, key: "fixture"), updated)
        XCTAssertTrue(fresh === Vocabulary.compiled(prefs.dictionary))
        XCTAssertTrue(previous === Vocabulary.compiled(old.dictionary))
    }

    func testConcurrentSetupsAndFinishesShareOneMatcherPerSource() {
        let prefix = (1...120).map { "term\($0)" }.joined(separator: "\n")
        let sources = [prefix + "\nname → Café", prefix + "\nname → Cafe\u{301}"]
        let lock = NSLock()
        var matchers = [Int: Vocabulary]()
        DispatchQueue.concurrentPerform(iterations: 12) { i in
            let index = i % sources.count
            var prefs = Preferences()
            prefs.dictionary = sources[index]
            XCTAssertEqual(try? SessionOptions(prefs, key: "fixture").words.count, 100)
            let result = Vocabulary.compiled(prefs.dictionary)
            let expected = index == 0 ? "Café" : "Cafe\u{301}"
            XCTAssertEqual(Array(result.apply(to: "name").utf8), Array(expected.utf8))
            lock.withLock {
                if let first = matchers[index] { XCTAssertTrue(first === result) }
                matchers[index] = result
            }
        }
    }
}
