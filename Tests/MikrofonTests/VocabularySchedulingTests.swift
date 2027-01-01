import XCTest
@testable import Mikrofon

@MainActor final class VocabularySchedulingTests: XCTestCase {
    func testFinalQueueUsesUTF8ByteLimit() {
        let atLimit = String(repeating: "é", count: 2048)
        let small = Vocabulary.finalQueue(for: Preset.dictionary)
        let regular = Vocabulary.finalQueue(for: String(repeating: "x", count: 100_000))
        XCTAssertFalse(small === regular)
        XCTAssertTrue(Vocabulary.finalQueue(for: atLimit) === small)
        XCTAssertTrue(Vocabulary.finalQueue(for: atLimit + "x") === regular)
    }

    // Hold the worker at a known point instead of relying on a slow regex or a short deadline.
    private func occupy(_ queue: DispatchQueue) async -> DispatchSemaphore {
        let busy = expectation(description: "Worker is occupied")
        let release = DispatchSemaphore(value: 0)
        queue.async {
            busy.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 15), .success)
        }
        await fulfillment(of: [busy], timeout: 5)
        return release
    }

    func testSmallFinalCanFinishWhileLargeFinalWaitsOnBusyWorker() async {
        let prefix = (1...100).map { "term\($0)" }.joined(separator: "\n")
        let large = prefix + String(repeating: "\n", count: 4096) + "alias -> Previous"
        let small = prefix + "\nalias -> Current"
        let release = await occupy(Vocabulary.finalQueue(for: large))

        let hints = Vocabulary.hints(large, prewarm: true)
        let requested = expectation(description: "Large final requested")
        var finished = false
        let previous = Task {
            requested.fulfill()
            let result = await Vocabulary.prepared(large)
            finished = true
            return result
        }
        await fulfillment(of: [requested], timeout: 5)
        XCTAssertEqual(Vocabulary.hints(small, prewarm: true), hints)
        let delivered = expectation(description: "Small final delivered before the worker resumes")
        let current = Task {
            let result = await Vocabulary.prepared(small)
            XCTAssertEqual(result?.apply(to: "alias"), "Current")
            delivered.fulfill()
            return result
        }
        await fulfillment(of: [delivered], timeout: 5)
        XCTAssertFalse(finished)
        release.signal()

        let old = await previous.value
        let fresh = await current.value
        XCTAssertEqual(old?.apply(to: "alias"), "Previous")
        let repeated = await Vocabulary.prepared(small)
        XCTAssertTrue(fresh === repeated)
    }

    func testQueuedSmallFinalReusesSameSnapshotBuiltWhileWaiting() async {
        let source = "alias -> Café"
        let release = await occupy(Vocabulary.finalQueue(for: source))
        let queued = expectation(description: "First small final requested")
        let abandoned = Task {
            queued.fulfill()
            return await Vocabulary.prepared(source)
        }
        await fulfillment(of: [queued], timeout: 5)
        abandoned.cancel()

        let requested = expectation(description: "Same-source retry requested")
        var finished = false
        let final = Task {
            requested.fulfill()
            let result = await Vocabulary.prepared(source)
            finished = true
            return result
        }
        await fulfillment(of: [requested], timeout: 5)

        // The prewarm or a synchronous preview can win the build before the final runs.
        _ = Vocabulary.hints(source, prewarm: true)
        let preview = await Task.detached { Vocabulary.compiled(source) }.value
        XCTAssertFalse(finished)
        release.signal()
        let skipped = await abandoned.value
        XCTAssertNil(skipped)
        let result = await final.value
        XCTAssertTrue(result === preview)
        XCTAssertEqual(result?.apply(to: "alias"), "Café")
    }
}
