import XCTest
@testable import TelegramCore

final class UploadByteBudgetTests: XCTestCase {
    private let kb = 1024

    func testReservesUpToTheLimitAndRefusesBeyond() {
        let budget = UploadByteBudget(limit: 1024 * kb)
        let id = budget.newWaiterId()
        XCTAssertTrue(budget.reserve(bytes: 512 * kb, holdsNothing: true, waiterId: id, wake: {}))
        XCTAssertTrue(budget.reserve(bytes: 512 * kb, holdsNothing: false, waiterId: id, wake: {}))
        XCTAssertFalse(budget.reserve(bytes: 512 * kb, holdsNothing: false, waiterId: id, wake: {}))
        XCTAssertEqual(budget.usedBytes, 1024 * kb)
    }

    func testAnUploadHoldingNothingAlwaysGetsOnePart() {
        let budget = UploadByteBudget(limit: 512 * kb)
        let first = budget.newWaiterId()
        let second = budget.newWaiterId()
        XCTAssertTrue(budget.reserve(bytes: 512 * kb, holdsNothing: true, waiterId: first, wake: {}))
        XCTAssertTrue(budget.reserve(bytes: 512 * kb, holdsNothing: true, waiterId: second, wake: {}), "over the limit, but never starved")
        XCTAssertFalse(budget.reserve(bytes: 512 * kb, holdsNothing: false, waiterId: second, wake: {}))
        XCTAssertEqual(budget.usedBytes, 1024 * kb)
    }

    func testAReleaseWakesEachRefusedUploadOnce() {
        let budget = UploadByteBudget(limit: 512 * kb)
        let holder = budget.newWaiterId()
        let waiter = budget.newWaiterId()
        XCTAssertTrue(budget.reserve(bytes: 512 * kb, holdsNothing: true, waiterId: holder, wake: {}))
        var wakes = 0
        XCTAssertFalse(budget.reserve(bytes: 512 * kb, holdsNothing: false, waiterId: waiter, wake: { wakes += 1 }))
        XCTAssertFalse(budget.reserve(bytes: 512 * kb, holdsNothing: false, waiterId: waiter, wake: { wakes += 1 }))
        budget.release(bytes: 512 * kb)
        XCTAssertEqual(wakes, 1)
        budget.release(bytes: 0)
        XCTAssertEqual(wakes, 1)
        XCTAssertEqual(budget.usedBytes, 0)
    }

    func testAForgottenWaiterIsNotWoken() {
        let budget = UploadByteBudget(limit: 512 * kb)
        let holder = budget.newWaiterId()
        let waiter = budget.newWaiterId()
        XCTAssertTrue(budget.reserve(bytes: 512 * kb, holdsNothing: true, waiterId: holder, wake: {}))
        var wakes = 0
        XCTAssertFalse(budget.reserve(bytes: 512 * kb, holdsNothing: false, waiterId: waiter, wake: { wakes += 1 }))
        budget.forget(waiterId: waiter)
        budget.release(bytes: 512 * kb)
        XCTAssertEqual(wakes, 0)
    }

    func testConcurrentReserveAndReleaseBalances() {
        let budget = UploadByteBudget(limit: 3 * 1024 * kb)
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            let id = budget.newWaiterId()
            var held = 0
            for _ in 0 ..< 2000 {
                if budget.reserve(bytes: 512 * self.kb, holdsNothing: held == 0, waiterId: id, wake: {}) {
                    held += 1
                }
                if held > 0 && Bool.random() {
                    budget.release(bytes: 512 * self.kb)
                    held -= 1
                }
            }
            budget.release(bytes: held * 512 * self.kb)
            budget.forget(waiterId: id)
        }
        XCTAssertEqual(budget.usedBytes, 0)
    }

    func testTheSharedBudgetIsTheMultiplexerPool() {
        XCTAssertEqual(UploadByteBudget.defaultLimit, 6 * 1024 * kb)
    }
}

final class StreamingUploadPolicyTests: XCTestCase {
    private let mb: Int64 = 1024 * 1024

    func testASmallEstimateStreamsFromTheStart() {
        XCTAssertEqual(StreamingUploadPolicy.chatVideoMinimumSize(estimatedBytes: 0), 0)
        XCTAssertEqual(StreamingUploadPolicy.chatVideoMinimumSize(estimatedBytes: 8 * mb), 0)
    }

    func testALargeOrUnknownEstimateKeepsTheTenMegabyteGate() {
        XCTAssertEqual(StreamingUploadPolicy.chatVideoMinimumSize(estimatedBytes: 8 * mb + 1), 10 * mb)
        XCTAssertEqual(StreamingUploadPolicy.chatVideoMinimumSize(estimatedBytes: 40 * mb), 10 * mb)
        XCTAssertEqual(StreamingUploadPolicy.chatVideoMinimumSize(estimatedBytes: nil), 10 * mb)
        XCTAssertEqual(StreamingUploadPolicy.chatVideoMinimumSize(estimatedBytes: -1), 10 * mb)
    }

    func testTheEstimateIsBitrateTimesDuration() {
        // 5.8 Mbps video + 64 kbps audio over 9 s is 6.6 MB (decimal): streams.
        let short = StreamingUploadPolicy.estimatedExportBytes(videoBitsPerSecond: 5_800_000, audioBitsPerSecond: 64_000, duration: 9)
        XCTAssertEqual(short, 6_597_000)
        XCTAssertEqual(StreamingUploadPolicy.chatVideoMinimumSize(estimatedBytes: short), 0)
        // 3.7 Mbps over 60 s is 28 MB: waits for 10 MB.
        let long = StreamingUploadPolicy.estimatedExportBytes(videoBitsPerSecond: 3_700_000, audioBitsPerSecond: 64_000, duration: 60)
        XCTAssertEqual(StreamingUploadPolicy.chatVideoMinimumSize(estimatedBytes: long), 10 * mb)
    }

    func testTrimAndBounceUseExportedDuration() {
        let short = StreamingUploadPolicy.estimatedExportBytes(videoBitsPerSecond: 1_600_000, audioBitsPerSecond: 64_000, duration: 60, trim: 5 ..< 10)
        XCTAssertEqual(short, 1_040_000)
        XCTAssertEqual(StreamingUploadPolicy.chatVideoMinimumSize(estimatedBytes: short), 0)
        let bounce = StreamingUploadPolicy.estimatedExportBytes(videoBitsPerSecond: 4_000_000, audioBitsPerSecond: nil, duration: 10, bounce: true)
        XCTAssertEqual(bounce, 10_000_000)
        XCTAssertEqual(StreamingUploadPolicy.chatVideoMinimumSize(estimatedBytes: bounce), StreamingUploadPolicy.bigFileLimit)
    }

    func testAnUnusableEstimateIsNil() {
        XCTAssertNil(StreamingUploadPolicy.estimatedExportBytes(videoBitsPerSecond: Int.max, audioBitsPerSecond: 1, duration: 10))
        XCTAssertNil(StreamingUploadPolicy.estimatedExportBytes(videoBitsPerSecond: nil, audioBitsPerSecond: 64_000, duration: 10))
        XCTAssertNil(StreamingUploadPolicy.estimatedExportBytes(videoBitsPerSecond: 0, audioBitsPerSecond: nil, duration: 10))
        XCTAssertNil(StreamingUploadPolicy.estimatedExportBytes(videoBitsPerSecond: 5_000_000, audioBitsPerSecond: nil, duration: 0))
        XCTAssertNil(StreamingUploadPolicy.estimatedExportBytes(videoBitsPerSecond: 5_000_000, audioBitsPerSecond: nil, duration: .infinity))
        XCTAssertNil(StreamingUploadPolicy.estimatedExportBytes(videoBitsPerSecond: 5_000_000, audioBitsPerSecond: nil, duration: .nan))
    }
}
