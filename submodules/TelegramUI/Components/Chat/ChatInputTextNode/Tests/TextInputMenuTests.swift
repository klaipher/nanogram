import XCTest
import UIKit
import ChatInputTextViewImpl
import TextInputMenu

@MainActor
final class TextInputMenuTests: XCTestCase {
    private final class MenuInteraction: UIEditMenuInteraction {
        var dismissals = 0

        override func dismissMenu() {
            self.dismissals += 1
        }
    }

    func testSpeechDismissesOnlyTheOriginatingFieldsMenu() {
        let active = UITextView()
        let other = UITextView()
        let first = MenuInteraction(delegate: nil)
        let second = MenuInteraction(delegate: nil)
        active.addInteraction(first)
        other.addInteraction(second)
        TextInputMenu.dismiss(in: active)
        TextInputMenu.dismiss(in: nil)
        XCTAssertEqual(first.dismissals, 1)
        XCTAssertEqual(second.dismissals, 0)
    }

    func testFormatPreservesSystemOrderAndFitsShortMenus() {
        let format = UIMenu(title: "Format", children: [])
        let suggested = ["Cut", "Copy", "Paste", "Look Up"].map { UIAction(title: $0) { _ in } }
        for position in [1, 3] {
            for count in 0 ... suggested.count {
                let system = Array(suggested.prefix(count))
                let result = TextInputMenu.inserting(format, into: system, at: position)
                var expected = system.map { $0.title }
                expected.insert("Format", at: min(position, count))
                XCTAssertEqual(result.map { $0.title }, expected)
            }
        }
    }

    func testPasteStillSupportsCustomMediaAndRespectsTheOwnerVeto() {
        let field = ChatInputTextViewImpl(frame: .zero, textContainer: nil, disableTiling: false)
        let paste = #selector(UIResponderStandardEditActions.paste(_:))
        XCTAssertTrue(field.canPerformAction(paste, withSender: nil))
        field.targetForAction = { _ in ChatInputTextViewImplTargetForAction(target: nil) }
        XCTAssertFalse(field.canPerformAction(paste, withSender: nil))
        field.targetForAction = nil
        field.shouldRespondToAction = { $0 != paste }
        XCTAssertFalse(field.canPerformAction(paste, withSender: nil))
        field.shouldRespondToAction = { _ in true }
        var offered = false
        field.shouldPaste = {
            offered = true
            return false
        }
        field.paste(nil)
        XCTAssertTrue(offered)
    }
}
