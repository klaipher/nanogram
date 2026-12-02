import XCTest
import QuartzCore
import UIKit
@testable import SemanticStatusNode

// A download's progress arc (and the other endless states) ran the node's display link and redrew it at the display
// rate whether or not it was on screen: a stalled download in a chat covered by another screen kept the main thread
// busy. The link now runs for those states only while the node is in the window hierarchy.
final class SemanticStatusNodeOffscreenAnimationTests: XCTestCase {
    private func makeNode() -> SemanticStatusNode {
        let node = SemanticStatusNode(backgroundNodeColor: .black, foregroundNodeColor: .white)
        node.frame = CGRect(x: 0.0, y: 0.0, width: 44.0, height: 44.0)
        let _ = node.view
        return node
    }

    private func setInHierarchy(_ node: SemanticStatusNode, _ value: Bool) {
        let _ = node.hierarchyTrackingLayer.action(forKey: value ? kCAOnOrderIn : kCAOnOrderOut)
    }

    func testProgressOffScreenDoesNotRunTheDisplayLink() {
        let node = self.makeNode()
        node.transitionToState(.progress(value: 0.3, cancelEnabled: true, appearance: nil, animateRotation: true), animated: false)
        XCTAssertFalse(node.isAnimatingForTesting, "a progress arc nobody sees ran the display link")
    }

    func testProgressRunsWhileOnScreenAndStopsWhenItLeaves() {
        let node = self.makeNode()
        node.transitionToState(.progress(value: 0.3, cancelEnabled: true, appearance: nil, animateRotation: true), animated: false)
        self.setInHierarchy(node, true)
        XCTAssertTrue(node.isAnimatingForTesting, "the progress arc does not turn on screen")
        self.setInHierarchy(node, false)
        XCTAssertFalse(node.isAnimatingForTesting, "the progress arc kept the display link after leaving the screen")
        self.setInHierarchy(node, true)
        XCTAssertTrue(node.isAnimatingForTesting, "the progress arc did not resume on return")
    }

    func testAStillStateNeverRunsTheDisplayLink() {
        let node = self.makeNode()
        self.setInHierarchy(node, true)
        node.transitionToState(.download, animated: false)
        XCTAssertFalse(node.isAnimatingForTesting)
    }
}
