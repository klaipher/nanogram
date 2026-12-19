import XCTest
import UIKit
import AsyncDisplayKit
import SwiftSignalKit
@testable import UniversalMediaPlayer

// The gallery scrubber drove a 60 fps display link for as long as the video played, also while the controls
// (and so the scrubber) were hidden at alpha 0. `isProgressAnimationSuspended` pauses that link.
@MainActor
final class MediaPlayerScrubbingNodeSuspensionTests: XCTestCase {
    // One window for the whole test run: freeing a shown window traps the next suite's run-loop spin.
    private static let window: UIWindow? = {
        // A hostless XCTest process may not have a UIApplication at all.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: {
            $0.session.role == .windowApplication && $0.activationState == .foregroundActive
        }) else { return nil }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0.0, y: 0.0, width: 200.0, height: 20.0)
        return window
    }()

    private func makeNode(withWindow: Bool = true) -> MediaPlayerScrubbingNode {
        let node = MediaPlayerScrubbingNode(content: .standard(lineHeight: 8.0, lineCap: .round, scrubberHandle: .none, backgroundColor: .gray, foregroundColor: .white, bufferingColor: .gray, chapters: []))
        node.frame = CGRect(x: 0.0, y: 0.0, width: 200.0, height: 20.0)
        if withWindow, let window = Self.window {
            window.addSubview(node.view)
            window.isHidden = false
            self.addTeardownBlock {
                node.view.removeFromSuperview()
                window.isHidden = true
            }
        } else {
            // Hostless tests have no scene. Load the same node and deliver the
            // foreground's visibility change without calling ASDisplayNode lifecycle methods.
            _ = node.view
            node.updateProgressHierarchy(true)
            self.addTeardownBlock {
                node.updateProgressHierarchy(false)
            }
        }
        return node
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
        let node = self.makeNode()
        self.setPlaying(node)
        XCTAssertTrue(node.isProgressLinkRunning)
    }

    func testSuspendedPlayingNodePausesTheLinkAndResumes() {
        let node = self.makeNode()
        self.setPlaying(node)
        XCTAssertTrue(node.isProgressLinkRunning)

        node.isProgressAnimationSuspended = true
        XCTAssertFalse(node.isProgressLinkRunning)

        node.isProgressAnimationSuspended = false
        XCTAssertTrue(node.isProgressLinkRunning)
    }

    func testSuspendedBeforeStatusNeverStartsTheLink() {
        let node = self.makeNode()
        node.isProgressAnimationSuspended = true
        self.setPlaying(node)
        XCTAssertFalse(node.isProgressLinkRunning)
    }

    func testDetachedPlaybackStopsUntilTheForegroundReturns() {
        let node = self.makeNode(withWindow: false)
        self.setPlaying(node)
        XCTAssertTrue(node.isProgressLinkRunning)
        node.updateProgressHierarchy(false)
        XCTAssertFalse(node.isProgressLinkRunning)
        node.updateProgressHierarchy(true)
        XCTAssertTrue(node.isProgressLinkRunning)
    }
}
