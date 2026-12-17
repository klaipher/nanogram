import XCTest
import MetalImageView
@testable import AnimationCompression

private final class FakeRenderer {
}

final class FrameBatchQueueTests: XCTestCase {
    private func makeQueue() -> FrameBatchQueue<(FakeRenderer, Int)> {
        return FrameBatchQueue<(FakeRenderer, Int)>(key: { ObjectIdentifier($0.0) })
    }
    
    // The frames of one tick, from different renderers, are one batch (one command buffer) opened once.
    func testFramesOfOneTickShareOneBatch() {
        let queue = self.makeQueue()
        let renderers = (0 ..< 6).map { _ in FakeRenderer() }
        var opened = 0
        var committed: [[Int]] = []
        for (index, renderer) in renderers.enumerated() {
            let added = queue.add((renderer, index))
            if added.opened {
                opened += 1
            }
            XCTAssertTrue(added.flushed.isEmpty)
        }
        // The flush scheduled by the opener runs after the tick's frames.
        committed.append(queue.takeOpen().map { $0.item.1 })
        committed.append(queue.takeOpen().map { $0.item.1 })
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(committed[0], [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(committed[1], [])
    }
    
    func testASecondFrameOfTheSameRendererFlushesTheBatch() {
        let queue = self.makeQueue()
        let a = FakeRenderer()
        let b = FakeRenderer()
        XCTAssertTrue(queue.add((a, 0)).opened)
        XCTAssertFalse(queue.add((b, 1)).opened)
        let added = queue.add((a, 2))
        XCTAssertEqual(added.flushed.map { $0.item.1 }, [0, 1])
        XCTAssertTrue(added.opened)
        XCTAssertEqual(queue.takeOpen().map { $0.item.1 }, [2])
    }
    
    func testSequenceNumbersFollowTheOrderFramesWereAdded() {
        let queue = self.makeQueue()
        let a = FakeRenderer()
        var sequences: [UInt64] = []
        for index in 0 ..< 5 {
            let added = queue.add((a, index))
            sequences.append(added.sequence)
            for entry in added.flushed {
                XCTAssertLessThan(entry.sequence, added.sequence)
            }
        }
        XCTAssertEqual(sequences, [1, 2, 3, 4, 5])
    }
    
    func testPresentationNeverShowsAnOlderFrameAfterANewerOne() {
        var order = FramePresentationOrder()
        XCTAssertTrue(order.accept(sequence: 3))
        XCTAssertFalse(order.accept(sequence: 2), "a batch committed late showed an older frame")
        XCTAssertFalse(order.accept(sequence: 3))
        XCTAssertTrue(order.accept(sequence: 4))
    }
}
