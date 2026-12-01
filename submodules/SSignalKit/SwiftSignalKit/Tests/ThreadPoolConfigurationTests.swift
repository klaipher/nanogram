import XCTest
import Foundation
@testable import SwiftSignalKit

final class ThreadPoolConfigurationTests: XCTestCase {
    func testPriorityMapsToQualityOfService() {
        XCTAssertEqual(ThreadPool.qualityOfService(forThreadPriority: 0.2), .utility)
        XCTAssertEqual(ThreadPool.qualityOfService(forThreadPriority: 0.5), .default)
        XCTAssertEqual(ThreadPool.qualityOfService(forThreadPriority: 1.0), .userInitiated)
    }

    /// Baked in on 2026-12-01 (was the dark `threadPoolQualityOfService` experiment on iOS): a priority pool's workers
    /// run at the mapped QoS class on every platform, never at a raw thread priority.
    func testPriorityPoolWorkersRunAtTheMappedQualityOfService() {
        for (priority, expected) in [(0.2, QOS_CLASS_UTILITY), (0.5, QOS_CLASS_DEFAULT), (1.0, QOS_CLASS_USER_INITIATED)] {
            let pool = ThreadPool(threadCount: 1, threadPriority: priority)
            let done = expectation(description: "task ran at \(priority)")
            var observed = QOS_CLASS_UNSPECIFIED
            pool.addTask(ThreadPoolTask { _ in
                observed = qos_class_self()
                done.fulfill()
            })
            wait(for: [done], timeout: 5.0)
            XCTAssertEqual(observed, expected, "priority \(priority)")
        }
    }

    func testPoolStillRunsTasks() {
        let pool = ThreadPool(threadCount: 2, threadPriority: 0.2)
        let done = expectation(description: "task ran")
        pool.addTask(ThreadPoolTask { _ in
            done.fulfill()
        })
        wait(for: [done], timeout: 5.0)
    }
}
