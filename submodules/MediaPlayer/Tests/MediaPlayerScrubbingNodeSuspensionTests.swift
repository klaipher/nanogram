import XCTest
import UIKit
import AsyncDisplayKit
import SwiftSignalKit
@testable import UniversalMediaPlayer

// The gallery scrubber drove a 60 fps display link for as long as the video played, also while the controls
// (and so the scrubber) were hidden at alpha 0. `isProgressAnimationSuspended` pauses that link.
final class MediaPlayerScrubbingNodeSuspensionTests: XCTestCase {
    private func makeNode() -> (MediaPlayerScrubbingNode, UIWindow) {
        let node = MediaPlayerScrubbingNode(content: .standard(lineHeight: 8.0, lineCap: .round, scrubberHandle: .none, backgroundColor: .gray, foregroundColor: .white, bufferingColor: .gray, chapters: []))
        node.frame = CGRect(x: 0.0, y: 0.0, width: 200.0, height: 20.0)
        let window = UIWindow(frame: CGRect(x: 0.0, y: 0.0, width: 200.0, height: 20.0))
        window.addSubview(node.view)
        window.isHidden = false
        return (node, window)
    }

    private func setPlaying(_ node: MediaPlayerScrubbingNode) {
        let status = MediaPlayerStatus(generationTimestamp: CACurrentMediaTime(), duration: 100.0, dimensions: CGSize(), timestamp: 10.0, baseRate: 1.0, seekId: 0, status: .playing, soundEnabled: true)
        node.status = .single(status)
        // The status is delivered on the main queue.
        let expectation = XCTestExpectation(description: "status delivered")
        DispatchQueue.main.async {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2.0)
    }

    func testPlayingNodeRunsTheLink() {
        let (node, window) = self.makeNode()
        self.setPlaying(node)
        XCTAssertTrue(node.isProgressLinkRunning)
        withExtendedLifetime(window) {}
    }

    func testSuspendedPlayingNodePausesTheLinkAndResumes() {
        let (node, window) = self.makeNode()
        self.setPlaying(node)
        XCTAssertTrue(node.isProgressLinkRunning)

        node.isProgressAnimationSuspended = true
        XCTAssertFalse(node.isProgressLinkRunning)

        node.isProgressAnimationSuspended = false
        XCTAssertTrue(node.isProgressLinkRunning)
        withExtendedLifetime(window) {}
    }

    func testSuspendedBeforeStatusNeverStartsTheLink() {
        let (node, window) = self.makeNode()
        node.isProgressAnimationSuspended = true
        self.setPlaying(node)
        XCTAssertFalse(node.isProgressLinkRunning)
        withExtendedLifetime(window) {}
    }
}
