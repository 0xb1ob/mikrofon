import XCTest
@testable import Mikrofon

@MainActor final class VocabularyCancellationTests: XCTestCase {
    // Hold the actual work item until the test chooses to dequeue it.
    private func queued(_ build: @escaping @Sendable () -> Vocabulary) async throws
        -> (task: Task<Vocabulary?, Never>, run: @Sendable () -> Void) {
        let enqueued = expectation(description: "Final queued")
        var work: (@Sendable () -> Void)?
        let task = Task {
            await Vocabulary.prepare(enqueue: { work = $0; enqueued.fulfill() }, build: build)
        }
        await fulfillment(of: [enqueued], timeout: 5)
        return (task, try XCTUnwrap(work))
    }

    func testAlreadyCancelledFinalSkipsEvenAReadyMatcher() async {
        let source = "hello → Bonjour"
        _ = Vocabulary.compiled(source)
        let task = Task { await Vocabulary.prepared(source) }
        task.cancel()
        let result = await task.value
        XCTAssertNil(result)
    }

    func testCancelledQueuedFinalSkipsBuildAndSameSourceRetrySucceeds() async throws {
        let source = "coffee → Café"
        let first = try await queued {
            XCTFail("Cancelled final started a build")
            return Vocabulary.compiled(source)
        }
        first.task.cancel()
        let retry = try await queued { Vocabulary.compiled(source) }
        first.run()
        retry.run()

        let skipped = await first.task.value
        let result = await retry.task.value
        XCTAssertNil(skipped)
        XCTAssertEqual(result?.apply(to: "coffee"), "Café")
        let cached = await Vocabulary.prepared(source)
        XCTAssertTrue(result === cached)
    }

    func testCancellationLeavesAnInProgressBuildAvailableForReuse() async throws {
        let source = "city → 東京"
        let started = expectation(description: "Builder running")
        let resume = DispatchSemaphore(value: 0)
        let first = try await queued {
            started.fulfill()
            resume.wait()
            return Vocabulary.compiled(source)
        }
        DispatchQueue.global().async(execute: first.run)
        await fulfillment(of: [started], timeout: 5)
        first.task.cancel()
        resume.signal()

        let result = await first.task.value
        let retry = await Vocabulary.prepared(source)
        XCTAssertTrue(result === retry)
        XCTAssertEqual(retry?.apply(to: "city"), "東京")
    }
}
