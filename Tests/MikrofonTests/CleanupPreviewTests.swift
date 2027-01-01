import XCTest
@testable import Mikrofon

@MainActor final class CleanupPreviewTests: XCTestCase {
    func testBothModesUseTheLastLocalAliasAndShareOneExample() async throws {
        let preview = CleanupPreview()
        var prefs = Preferences()
        let hints = (1...100).map { "term\($0)" }.joined(separator: "\n")
        for source in [prefs.dictionary, hints + "\nlogs → Café", hints + "\nlogs → Cafe\u{301}"] {
            prefs.dictionary = source
            XCTAssertNil(preview.text(for: prefs))
            preview.request(source as NSString)
            await preview.worker?.value
            for mode in [CleanupMode.instant, .off] {
                prefs.cleanup = mode
                let expected = TextProcessing.finish(CleanupPreview.sample, settings: prefs)
                let actual = try XCTUnwrap(preview.text(for: prefs))
                XCTAssertEqual(Array(actual.utf8), Array(expected.utf8))
            }
            prefs.cleanup = .ai
            XCTAssertNil(preview.text(for: prefs))
            preview.cancel()
            preview.request(source as NSString)
            XCTAssertNil(preview.worker)
            prefs.cleanup = .instant
        }
    }

    func testOnlyLatestVisibleRequestRunsAfterAnInFlightBuild() async {
        for disappear in [false, true] {
            let started = expectation(description: "Worker entered the matcher")
            let resume = DispatchSemaphore(value: 0)
            let preview = CleanupPreview { source in
                XCTAssertFalse(Thread.isMainThread)
                if source == "logs -> first" {
                    started.fulfill()
                    XCTAssertEqual(resume.wait(timeout: .now() + 5), .success)
                } else {
                    XCTAssertFalse(disappear)
                    XCTAssertEqual(source, "logs -> latest")
                }
                return CleanupPreview.Example(source)
            }
            var changes = 0
            let subscription = preview.objectWillChange.sink { changes += 1 }
            preview.request("logs -> first")
            await fulfillment(of: [started], timeout: 5)
            preview.cancel()
            for i in 1...50 { preview.request("logs -> discarded\(i)" as NSString) }
            var prefs = Preferences()
            prefs.dictionary = "logs -> latest"
            preview.request(prefs.dictionary as NSString)
            prefs.cleanup = .off
            if disappear { preview.cancel() }
            resume.signal()
            await preview.worker?.value
            subscription.cancel()
            XCTAssertEqual(changes, disappear ? 0 : 1)
            XCTAssertEqual(preview.text(for: prefs), disappear ? nil : "Um, can you, uh, check the latest?")
        }
    }
}
