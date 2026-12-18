import XCTest
@testable import EntityKeyboard

final class EmojiPlaceholderRenderTests: XCTestCase {
    private final class Jobs {
        private var jobs: [() -> Void] = []

        func enqueue(_ job: @escaping () -> Void) {
            self.jobs.append(job)
        }

        func drain() {
            let queued = self.jobs
            self.jobs.removeAll()
            queued.forEach { $0() }
        }
    }

    private final class Bitmap {
        let bytes = Data(count: 25_600)
    }

    private final class Probe {
        weak var bitmap: Bitmap?
    }

    func testOwnerDismissedBeforeDrawingReleasesInputAndSkipsWork() {
        let worker = Jobs()
        let main = Jobs()
        weak var input: NSObject?
        var render: EmojiPlaceholderRender<Bitmap>?
        do {
            let token = NSObject()
            input = token
            render = EmojiPlaceholderRender(on: worker.enqueue, deliverOn: main.enqueue, draw: { [token] in
                _ = token
                XCTFail("Rendered a discarded placeholder")
                return Bitmap()
            }, apply: { _ in XCTFail("Delivered after dismissal") })
        }
        XCTAssertNotNil(render)
        XCTAssertNotNil(input)
        render = nil
        XCTAssertNil(input)
        worker.drain()
        main.drain()
    }

    func testCancelledDuringDrawingDoesNotKeepTheResult() {
        let worker = Jobs()
        let main = Jobs()
        let probe = Probe()
        var render: EmojiPlaceholderRender<Bitmap>?
        render = EmojiPlaceholderRender(on: worker.enqueue, deliverOn: main.enqueue, draw: {
            let bitmap = Bitmap()
            probe.bitmap = bitmap
            render = nil
            return bitmap
        }, apply: { _ in XCTFail("Delivered stale bitmap") })
        XCTAssertNotNil(render)
        worker.drain()
        XCTAssertNil(render)
        XCTAssertNil(probe.bitmap)
        main.drain()
    }

    func testDiscardingPagerReleasesAllBitmapsWhileMainQueueIsBusy() {
        let worker = Jobs()
        let main = Jobs()
        let probes = (0 ..< 696).map { _ in Probe() }
        var renders = probes.map { probe in
            EmojiPlaceholderRender(on: worker.enqueue, deliverOn: main.enqueue, draw: {
                let bitmap = Bitmap()
                probe.bitmap = bitmap
                return bitmap
            }, apply: { _ in XCTFail("Delivered after dismissal") })
        }
        worker.drain()
        XCTAssertEqual(probes.compactMap { $0.bitmap?.bytes.count }.reduce(0, +), renders.count * 25_600)
        renders.removeAll()
        XCTAssertTrue(probes.allSatisfy { $0.bitmap == nil })
        main.drain()
    }

    func testVisibleOwnerReceivesTheOriginalBitmapExactlyOnce() {
        let worker = Jobs()
        let main = Jobs()
        let probe = Probe()
        var delivered = 0
        let render = EmojiPlaceholderRender(on: worker.enqueue, deliverOn: main.enqueue, draw: {
            let bitmap = Bitmap()
            probe.bitmap = bitmap
            return bitmap
        }, apply: { bitmap in
            XCTAssertTrue(probe.bitmap === bitmap)
            delivered += 1
        })
        withExtendedLifetime(render) {
            worker.drain()
            XCTAssertNotNil(probe.bitmap)
            XCTAssertEqual(delivered, 0)
            main.drain()
            main.drain()
            XCTAssertEqual(delivered, 1)
            XCTAssertNil(probe.bitmap)
        }
    }
}
