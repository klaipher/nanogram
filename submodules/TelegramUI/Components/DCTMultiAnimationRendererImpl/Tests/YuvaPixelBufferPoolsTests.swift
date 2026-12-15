import Foundation
import UIKit
import XCTest
@testable import DCTMultiAnimationRendererImpl

final class YuvaPixelBufferPoolsTests: XCTestCase {
    func testFlushForgetsPoolsAndKeepsBuffersInUseValid() {
        let pools = YuvaPixelBufferPools()
        let held = pools.makeBuffer(width: 64, height: 64)
        XCTAssertNotNil(held)
        XCTAssertNotNil(pools.makeBuffer(width: 96, height: 96))
        XCTAssertEqual(pools.poolCount, 2)
        pools.flush()
        XCTAssertEqual(pools.poolCount, 0)
        if let held {
            XCTAssertEqual(CVPixelBufferGetWidth(held), 64, "a buffer a layer still shows stays valid")
        }
        XCTAssertNotNil(pools.makeBuffer(width: 64, height: 64), "the next frame recreates the pool")
        XCTAssertEqual(pools.poolCount, 1)
    }

    func testBackgroundAndMemoryWarningFlushThePools() {
        let pools = YuvaPixelBufferPools()
        XCTAssertNotNil(pools.makeBuffer(width: 32, height: 32))
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(pools.poolCount, 0)
        XCTAssertNotNil(pools.makeBuffer(width: 32, height: 32))
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(pools.poolCount, 0)
    }
}
