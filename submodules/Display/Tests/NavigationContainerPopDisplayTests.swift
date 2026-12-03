import XCTest
import UIKit
import AsyncDisplayKit
@testable import Display

/// A screen's node that records each display the container asks of it (true: drawn at once, on the main thread).
private final class DisplayRecordingNode: ASDisplayNode {
    var requests: [Bool] = []

    override func recursivelyEnsureDisplaySynchronously(_ synchronously: Bool) {
        self.requests.append(synchronously)
        super.recursivelyEnsureDisplaySynchronously(synchronously)
    }
}

private final class DisplayRecordingScreen: ViewController {
    let node = DisplayRecordingNode()

    init() {
        super.init(navigationBarPresentationData: nil)
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadDisplayNode() {
        self.displayNode = self.node
    }
}

/// Review W3: the screen beneath the top one is prepared (drawn off screen) and, when its rows change while covered,
/// drawn again at most once per 10 s. A pop by the back button inside that wait draws the changed rows as it inserts the
/// screen, as a swipe's start does; a pop to a screen whose preparation still holds draws nothing on the main thread.
final class NavigationContainerPopDisplayTests: XCTestCase {
    private let size = CGSize(width: 390.0, height: 844.0)
    private let time = ManualAnimationTime()

    private var layout: ContainerViewLayout {
        return ContainerViewLayout(size: self.size, metrics: LayoutMetrics(widthClass: .compact, heightClass: .regular, orientation: nil), deviceMetrics: .iPhone13, intrinsicInsets: UIEdgeInsets(), safeInsets: UIEdgeInsets(), reservedCorners: .none, division: nil, additionalInsets: UIEdgeInsets(), statusBarHeight: nil, inputHeight: nil, inputHeightIsInteractivellyChanging: false, inVoiceOver: false, presentedInFormSheet: false)
    }

    override func setUp() {
        super.setUp()
        self.time.attach()
    }

    override func tearDown() {
        self.time.detach()
        super.tearDown()
    }

    /// Frames of 1/240 s: the transition's clock moves on (running any deadline due).
    private func tick(_ container: NavigationContainer, seconds: CGFloat) {
        let steps = Int((seconds * 240.0).rounded())
        for _ in 0 ..< steps {
            container.transitionCoordinatorForTesting?.progressDriverForTesting?.tick(dt: 1.0 / 240.0)
            self.time.advance(by: 1.0 / 240.0)
        }
    }

    /// `a` beneath `b`, `a` prepared: its node has been asked for the preparation's display only.
    private func preparedStack(_ a: DisplayRecordingScreen, _ b: ViewController) -> NavigationContainer {
        let container = NavigationContainer(isFlat: false, controllerRemoved: { _ in })
        container.frame = CGRect(origin: CGPoint(), size: self.size)
        container.isInFocus = true
        container.update(layout: self.layout, canBeClosed: false, controllers: [a], transition: .immediate)
        container.update(layout: self.layout, canBeClosed: false, controllers: [a, b], transition: .immediate)
        XCTAssertNil(a.node.supernode, "covered")
        a.node.requests = []
        container.preparePopNowForTesting()
        XCTAssertEqual(a.node.requests, [false], "prepared: its display started off screen")
        return container
    }

    func testABackButtonPopAfterACoveredChangeDrawsTheScreenAsItInsertsIt() {
        let a = DisplayRecordingScreen()
        let b = ViewController(navigationBarPresentationData: nil)
        let container = self.preparedStack(a, b)
        // A row of the covered list changed: its refresh waits out the 10 s from the preparation.
        NotificationCenter.default.post(name: NavigationPopPreparation<ContainerViewLayout>.contentDidChangeNotification, object: a.node.view)
        XCTAssertEqual(a.node.requests, [false], "not drawn again before the interval")

        container.update(layout: self.layout, canBeClosed: false, controllers: [a], transition: .animated(duration: 0.5, curve: .spring))
        XCTAssertTrue(a.node.supernode === container, "the pop inserted it")
        XCTAssertEqual(a.node.requests, [false, true], "drawn as the pop inserts it")
        self.tick(container, seconds: 2.0)
        XCTAssertNil(container.transitionCoordinatorForTesting)
        XCTAssertTrue(container.topControllerForTesting === a)
    }

    func testABackButtonPopToAnUnchangedPreparedScreenDrawsNothingAtOnce() {
        let a = DisplayRecordingScreen()
        let b = ViewController(navigationBarPresentationData: nil)
        let container = self.preparedStack(a, b)

        container.update(layout: self.layout, canBeClosed: false, controllers: [a], transition: .animated(duration: 0.5, curve: .spring))
        XCTAssertTrue(a.node.supernode === container, "the pop inserted it")
        XCTAssertEqual(a.node.requests, [false], "the preparation's drawing holds")
        self.tick(container, seconds: 2.0)
        XCTAssertNil(container.transitionCoordinatorForTesting)
        XCTAssertTrue(container.topControllerForTesting === a)
    }

    func testAChangeOfAnotherScreenDoesNotDrawThePoppedOne() {
        let a = DisplayRecordingScreen()
        let b = ViewController(navigationBarPresentationData: nil)
        let container = self.preparedStack(a, b)
        // A list outside the prepared screen (the top screen's own) changed.
        NotificationCenter.default.post(name: NavigationPopPreparation<ContainerViewLayout>.contentDidChangeNotification, object: b.displayNode.view)

        container.update(layout: self.layout, canBeClosed: false, controllers: [a], transition: .animated(duration: 0.5, curve: .spring))
        XCTAssertEqual(a.node.requests, [false])
        self.tick(container, seconds: 2.0)
    }
}
