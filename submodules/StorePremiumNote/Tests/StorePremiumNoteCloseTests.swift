import XCTest
import StorePremiumNote

final class StorePremiumNoteCloseTests: XCTestCase {
    func testCloseRemovesTheHostOnce() {
        var removed = 0
        let closer = StorePremiumNoteClose(removeHost: { removed += 1 })
        closer.close()
        closer.close()
        XCTAssertEqual(removed, 1)
        XCTAssertTrue(closer.isClosed)
    }

    // Outside tap, Escape and VoiceOver's escape gesture end the alert through `dismissed(true)` and never run the OK
    // action: the host must still go, once.
    func testDismissalWithoutAnActionRemovesTheHostOnce() {
        var removed = 0
        let closer = StorePremiumNoteClose(removeHost: { removed += 1 })
        let dismissed = closer.dismissedHandler(keeping: nil)
        dismissed(true)
        XCTAssertEqual(removed, 1)
        dismissed(false)
        XCTAssertEqual(removed, 1)
    }

    func testOkActionThenAutomaticDismissalRemovesTheHostOnce() {
        var removed = 0
        let closer = StorePremiumNoteClose(removeHost: { removed += 1 })
        let okAction: () -> Void = { closer.close() }
        let dismissed = closer.dismissedHandler(keeping: nil)
        okAction()
        dismissed(false)
        XCTAssertEqual(removed, 1)
    }

    func testAnExistingDismissedHandlerIsKept() {
        var previousCalls: [Bool] = []
        var removed = 0
        let closer = StorePremiumNoteClose(removeHost: { removed += 1 })
        closer.dismissedHandler(keeping: { previousCalls.append($0) })(true)
        XCTAssertEqual(previousCalls, [true])
        XCTAssertEqual(removed, 1)
    }
}
