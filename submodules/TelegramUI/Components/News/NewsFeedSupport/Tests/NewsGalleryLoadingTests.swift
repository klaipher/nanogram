import XCTest
import CoreGraphics
@testable import NewsFeedSupport

/// `newsGalleryLoadsItem` (Nanogram): a gallery's pictures load a strip ahead of the scroll, not all at once.
final class NewsGalleryLoadingTests: XCTestCase {
    /// A 390 pt strip at rest, its content inset by the 62 pt column (bounds start at -62).
    private let strip = CGRect(x: -62.0, y: 0.0, width: 390.0, height: 270.0)

    private func item(_ index: Int, width: CGFloat = 190.0) -> CGRect {
        return CGRect(x: CGFloat(index) * (width + 4.0), y: 0.0, width: width, height: 270.0)
    }

    func testTheItemsOnScreenAndAStripAheadLoad() {
        // On screen: items 0 and 1 (0...384 of -62...328); a strip ahead reaches 718: items 2 and 3 too.
        for index in 0 ..< 4 {
            XCTAssertTrue(newsGalleryLoadsItem(itemFrame: self.item(index), visibleBounds: self.strip), "item \(index)")
        }
    }

    func testItemsFurtherAheadWait() {
        // Item 4 starts at 776, past 718.
        for index in 4 ..< 10 {
            XCTAssertFalse(newsGalleryLoadsItem(itemFrame: self.item(index), visibleBounds: self.strip), "item \(index)")
        }
    }

    func testScrollingBringsTheNextOnesIn() {
        let scrolled = self.strip.offsetBy(dx: 600.0, dy: 0.0)
        XCTAssertTrue(newsGalleryLoadsItem(itemFrame: self.item(6), visibleBounds: scrolled))
        // Behind the strip, within a strip's width: still loaded (it was); further behind it would be too, once loaded.
        XCTAssertTrue(newsGalleryLoadsItem(itemFrame: self.item(0), visibleBounds: scrolled))
        XCTAssertFalse(newsGalleryLoadsItem(itemFrame: self.item(9), visibleBounds: scrolled))
    }

    func testAStripNotLaidOutLoadsEverything() {
        XCTAssertTrue(newsGalleryLoadsItem(itemFrame: self.item(9), visibleBounds: .zero))
    }
}
