import XCTest
@testable import Mikrofon

final class VocabularyPrewarmTests: XCTestCase {
    private typealias Snapshot = Vocabulary.Snapshot

    @MainActor func testReturnToActivePrewarmDropsOnlySpeculativeWork() async {
        let a = "alias -> Active"
        let b = "alias -> Other"
        // Drive the worker's dequeue on its serial queue so no build can race the lookups.
        Snapshot.queue.sync {
            let active = Snapshot.lookup(a, prewarm: true)
            XCTAssertTrue(Snapshot.takePending() === active)
            let other = Snapshot.lookup(b, prewarm: true)
            XCTAssertTrue(Snapshot.lookup(a, prewarm: true) === active)
            XCTAssertNil(Snapshot.takePending())
            XCTAssertNil(other.ready)
            _ = active.compiled()
        }

        let demanded: Vocabulary? = await Vocabulary.prepared(b)
        XCTAssertEqual(demanded?.apply(to: "alias"), "Other")
        XCTAssertTrue(demanded === Vocabulary.compiled(b))
    }

    func testReadyReturnAndRepeatedRequestsKeepOnlyLastPrewarm() {
        let a = "alias -> Ready"
        let b = "alias -> Pending"
        Snapshot.queue.sync {
            let ready = Snapshot.lookup(a, prewarm: true)
            XCTAssertTrue(Snapshot.takePending() === ready)
            let value = ready.compiled()
            let other = Snapshot.lookup(b, prewarm: true)
            for _ in 0..<3 {
                XCTAssertTrue(Snapshot.lookup(a, prewarm: true).ready === value)
                XCTAssertNil(Snapshot.takePending())
                XCTAssertTrue(Snapshot.lookup(b, prewarm: true) === other)
            }
            _ = Vocabulary.hints(b, prewarm: true)
            _ = Vocabulary.hints(a)
            XCTAssertTrue(Snapshot.takePending() === other)
            XCTAssertNil(Snapshot.takePending())
            _ = other.compiled()
        }
    }
}
