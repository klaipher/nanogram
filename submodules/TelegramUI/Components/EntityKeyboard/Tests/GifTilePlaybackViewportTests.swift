import Foundation
import XCTest
@testable import EntityKeyboard

final class GifTilePlaybackViewportTests: XCTestCase {
    private let tile = CGRect(x: 0, y: 420, width: 120, height: 120)

    private func viewport(_ y: CGFloat, attached: Bool = true, top: CGFloat = 0, bottom: CGFloat = 0) -> GifTilePlaybackViewport {
        let scroll = CGRect(x: 0, y: y, width: 360, height: 360)
        return GifTilePlaybackViewport(scrollBounds: scroll,
            contentClip: CGRect(x: 0, y: y + top, width: 360, height: 360 - top),
            panelClip: CGRect(x: 0, y: y, width: 360, height: 360 - bottom),
            attached: attached)
    }

    func testOffscreenPrefetchRowsDoNotStartFullVideo() {
        XCTAssertFalse(viewport(0).shows(tile))
        XCTAssertFalse(viewport(60).shows(tile))
        XCTAssertTrue(viewport(60.5).shows(tile))
        XCTAssertTrue(viewport(539.5).shows(tile))
        XCTAssertFalse(viewport(540).shows(tile))
    }

    func testSearchClipAndPanelClipAreBothAppliedInContentCoordinates() {
        XCTAssertTrue(viewport(510).shows(tile))
        XCTAssertFalse(viewport(510, top: 54).shows(tile))
        XCTAssertTrue(viewport(485, top: 54).shows(tile))
        XCTAssertFalse(viewport(78, bottom: 18).shows(tile))
        XCTAssertTrue(viewport(79, bottom: 18).shows(tile))
        XCTAssertFalse(viewport(400).shows(tile.offsetBy(dx: 360, dy: 0)))
        XCTAssertFalse(viewport(400, bottom: 360).shows(tile))
    }

    func testReusedTileChangesOnlyWhenCrossingTheViewportOrLeavingTheWindow() {
        var active = false
        var transitions: [Bool] = []
        for state in [viewport(0), viewport(63), viewport(70), viewport(320), viewport(510), viewport(540),
                      viewport(580), viewport(535), viewport(534), viewport(534, attached: false), viewport(534)] {
            let visible = state.shows(tile)
            if active != visible {
                active = visible
                transitions.append(visible)
            }
        }
        XCTAssertEqual(transitions, [true, false, true, false, true])
    }
}
